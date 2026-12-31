// 只在受信任的 automation 工作区执行。使用 Git 对象完成快进镜像、候选合并和发布，
// 不检出或运行应用代码。任务间仅传递本次运行的候选包与已验收附件。
import {execFileSync, spawnSync} from 'node:child_process'
import {appendFileSync, readFileSync, writeFileSync, mkdirSync} from 'node:fs'
import {resolve} from 'node:path'
import {fileURLToPath} from 'node:url'
import assert from 'node:assert/strict'

const fork='GdUniverse/VoiceInk'
const origin='Beingpax/VoiceInk'
const repo='repository.git'
const env=process.env
const run=(file,args,cwd='.')=>execFileSync(file,args,{cwd, encoding:'utf8', maxBuffer:32*1024*1024}).trim()
const git=(...args)=>run('git',args,repo)
const gh=(...args)=>run('gh',args)
const api=path=>JSON.parse(gh('api',path))
const log=message=>{
  console.log(message)
  if(env.GITHUB_STEP_SUMMARY) appendFileSync(env.GITHUB_STEP_SUMMARY,message+'\n')
}

// git merge-tree 不执行来自仓库的钩子。保留正常的双亲历史，冲突时没有任何候选分支写入。
export function mergeCandidate(dir,current,target,tag) {
  if(spawnSync('git',['merge-base','--is-ancestor',target,current],{cwd:dir}).status===0) return current
  const result=spawnSync('git',['merge-tree','--write-tree','--name-only',current,target],{cwd:dir, encoding:'utf8'})
  if(result.status!==0) {
    const paths=result.stdout.split('\n').slice(1).join('\n').split('\n\n')[0]
    throw Error(`合并 ${tag} 失败，请在 fix 分支同时保留双方改动。冲突文件\n${paths}\n${result.stderr}`)
  }
  const tree=result.stdout.split('\n')[0]
  return run('git',['commit-tree',tree,'-p',current,'-p',target,'-m',`merge(upstream): 合并正式版 ${tag}`],dir)
}

// 版本号来自已经发布的记录。构建失败重跑不依赖上游继续发布。
export function planVersion(source,history) {
  const previous=history.find(item=>item.tag===source.tag)
  const latest=history.reduce((a,b)=>!a || b.number>a.number ? b:a,null)
  if(previous && previous.upstream!==source.upstream) throw Error('上游重新指向已发布标签')
  if(latest && latest.tag!==source.tag) {
    const parts=s=>s.slice(1).split('.').map(Number)
    const next=parts(source.tag), old=parts(latest.tag)
    const delta=[0,1,2].map(i=>(next[i]??0)-(old[i]??0)).find(x=>x)
    if(!(delta>0)) throw Error('拒绝上游回退')
  }
  if(latest?.commit===source.commit && latest.tag===source.tag) return null
  const number=Math.max(source.build,(latest?.number??0)+1)
  assert.ok(Number.isSafeInteger(number) && number>0)
  return {...source,number,release:`local-${source.tag}-b${number}`}
}

function history() {
  const releases=JSON.parse(gh('api','--paginate','--slurp',`repos/${fork}/releases?per_page=100`)).flat()
  return releases.filter(r=>!r.draft && !r.prerelease && r.tag_name.startsWith('local-')).map(r=>{
    const meta=JSON.parse(r.body.match(/<!-- voiceink (.+) -->/)?.[1]??'null')
    assert.ok(meta && meta.release===r.tag_name && Number.isSafeInteger(meta.number),'已发布记录缺少版本信息')
    assert.equal(git('rev-parse','refs/tags/'+r.tag_name+'^{commit}'),meta.commit)
    return meta
  })
}

function fetchRefs() {
  run('git',['init','--bare','-q',repo])
  git('config','user.name','github-actions[bot]')
  git('config','user.email','41898282+github-actions[bot]@users.noreply.github.com')
  git('config','credential.helper','!gh auth git-credential')
  git('remote','add','fork',`https://github.com/${fork}.git`)
  git('fetch','--quiet','--no-tags','fork','refs/heads/*:refs/remotes/fork/*','refs/tags/local-*:refs/tags/local-*')
  const stable=api(`repos/${origin}/releases/latest`)
  const tag=stable.tag_name
  assert.match(tag,/^v\d+\.\d+(?:\.\d+)?$/)
  assert.ok(!stable.draft && !stable.prerelease)
  git('fetch','--quiet','--no-tags',`https://github.com/${origin}.git`,'refs/heads/main:refs/remotes/upstream/main',`refs/tags/${tag}:refs/tags/${tag}`)
  const upstream=git('rev-parse',tag+'^{commit}')
  git('merge-base','--is-ancestor',upstream,'upstream/main')
  const base=git('rev-parse','fork/gduniverse')
  const main=git('rev-parse','upstream/main')
  return {base,upstream,main,tag}
}

// 依赖来源、签名权限或脚本变化需审查。常规 Swift 与资源更新继续自动合并。
function guardChanges(base,commit) {
  const changed=git('diff','--name-only',base,commit,'--','.github/workflows','.github/actions',
    'Makefile','scripts','*.xcconfig','*.entitlements','release/ForkPublicKey.txt','VoiceInk/App/Updates',
    'VoiceInk/Features/Dictionary/Sync','Tests/VoiceInkTests/Dictionary*','Tests/VoiceInkTests/Fork*')
  assert.ok(!changed,'需要人工审查受保护的变更\n'+changed)
  const project=git('diff',base,commit,'--','VoiceInk.xcodeproj/project.pbxproj')
  assert.ok(!/^[+-].*(shellScript|PBXShellScriptBuildPhase|repositoryURL|packagePlugin|CODE_SIGN|VOICEINK_INFO_PLIST)/m.test(project),'需要审查新构建步骤或依赖来源')
  const lock='VoiceInk.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
  const packages=ref=>JSON.parse(git('show',ref+':'+lock)).pins
  const previous=packages(base)
  for(const pin of packages(commit)) {
    assert.ok(previous.some(p=>p.identity===pin.identity && p.location===pin.location),'未经审查的依赖 '+pin.identity)
    if(pin.identity==='sparkle') assert.equal(pin.state.version,'2.11.2')
  }
  assert.equal(git('show',commit+':release/ForkPublicKey.txt'),readFileSync('expected-key','utf8').trim())
  assert.equal(git('ls-tree','-r','--name-only',commit,'--','.github/workflows'),'')
}

// 只排除定制版说明和上游首页，配置、依赖、测试及实际源码发生变化仍走完整验收。
export function onlyDocumentation(dir,previous,current) {
  return run('git',['diff','--no-renames','--name-only',previous,current,'--','.',
    ':(exclude)README.md',':(exclude)FORK.md'],dir)===''
}

function prepare() {
  const {base,upstream,main,tag}=fetchRefs()
  log('目标正式版 '+tag)
  git('merge-base','--is-ancestor','fork/main',main)
  const flows=git('diff','--name-only','fork/main',main,'--','.github/workflows')
  assert.ok(!flows,'镜像遇到工作流变更，必须先核查\n'+flows)
  if(git('rev-parse','fork/main')!==main) git('push','fork',main+':refs/heads/main')
  const published=history()
  for(const old of published) {
    git('merge-base','--is-ancestor',old.upstream,upstream)
    git('merge-base','--is-ancestor',old.commit,base)
  }
  const commit=mergeCandidate(repo,base,upstream,tag)
  guardChanges(base,commit)
  const project=git('show',upstream+':VoiceInk.xcodeproj/project.pbxproj')
  const build=Number(project.match(/CURRENT_PROJECT_VERSION = (\d+);/)?.[1])
  const meta=planVersion({base,upstream,tag,commit,build},published)
  if(!meta) return log('该正式版和定制源码已经发布。')
  const last=published.find(item=>item.number===Math.max(...published.map(row=>row.number)))
  if(last?.tag===tag && onlyDocumentation(repo,last.commit,commit)) {
    return log('仅有说明文档变化，不向用户重复推送应用。')
  }
  log('待验证 '+meta.release)
  mkdirSync('candidate')
  git('update-ref','refs/heads/candidate',commit)
  git('bundle','create',resolve('candidate/source.bundle'),'refs/heads/candidate')
  writeFileSync('candidate/meta.json',JSON.stringify(meta))
  appendFileSync(env.GITHUB_OUTPUT,`build=true\nnumber=${meta.number}\ntag=${tag}\nrelease=${meta.release}\n`)
}

// 发布任务从本次可信合并任务取回原始对象，不能采用编译任务返回的 Git 引用。
function publish() {
  const meta=JSON.parse(readFileSync('candidate/meta.json'))
  const {base,upstream,tag}=fetchRefs()
  assert.equal(base,meta.base,'定制分支已更新，下轮重新合并')
  assert.equal(tag,meta.tag)
  assert.equal(upstream,meta.upstream)
  git('fetch','-q',resolve('candidate/source.bundle'),'refs/heads/candidate')
  assert.equal(git('rev-parse','FETCH_HEAD'),meta.commit)
  git('merge-base','--is-ancestor',base,meta.commit)
  git('merge-base','--is-ancestor',upstream,meta.commit)
  assert.deepEqual(planVersion(meta,history()),meta,'发布状态已改变')
  if(base!==meta.commit) git('push','fork',meta.commit+':refs/heads/gduniverse')
  const options=['-R',fork]
  const names=['VoiceInk.zip','Licenses.zip','VoiceInk-Source.zip','appcast.xml']
  const notes=[
    'VoiceInk — GdUniverse Edition · 非官方独立构建（macOS 15+，Apple Silicon）。',
    '感谢 Prakash Joshi Pax 和贡献者。基于 [VoiceInk '+tag+'](https://github.com/Beingpax/VoiceInk/releases/tag/'+tag+')。',
    '请下载 VoiceInk.zip。应用使用 ad-hoc 签名，未经 Apple 公证。更新使用本仓库的 Sparkle 签名。',
    '词典同步默认关闭。文件夹模拟测试不代表真实多设备云盘验证。安装前请备份数据。',
    '[使用说明](https://github.com/GdUniverse/VoiceInk#readme) · [定制修改](https://github.com/GdUniverse/VoiceInk/blob/'+meta.release+'/FORK.md) · 许可与对应源码见附件。',
    '<!-- voiceink '+JSON.stringify(meta)+' -->'
  ].join('\n\n')
  const existing=JSON.parse(gh('api','--paginate','--slurp',`repos/${fork}/releases?per_page=100`)).flat().find(r=>r.tag_name===meta.release)
  if(existing) {
    assert.ok(existing.draft && existing.target_commitish===meta.commit,'已有同名版本，请核查，禁止覆盖')
    gh('release','upload',meta.release,...names.map(n=>'out/'+n),'--clobber',...options)
  } else {
    gh('release','create',meta.release,...names.map(n=>'out/'+n),'--draft','--target',meta.commit,
      '--title','VoiceInk — GdUniverse Edition '+meta.release,'--notes',notes,...options)
  }
  gh('release','download',meta.release,'--dir','download',...options)
  for(const name of names) run('cmp',['out/'+name,'download/'+name])
  assert.equal(api(`repos/${fork}/git/ref/heads/gduniverse`).object.sha,meta.commit)
  gh('release','edit',meta.release,'--draft=false','--latest',...options)
  log('已发布 '+meta.release)
}

if(process.argv[1]===fileURLToPath(import.meta.url)) {
  try {
    assert.equal(env.GITHUB_REPOSITORY,fork)
    assert.equal(env.GITHUB_REF,'refs/heads/automation')
    if(process.argv[2]==='prepare') prepare()
    else if(process.argv[2]==='publish') publish()
    else throw Error('需要 prepare 或 publish')
  } catch(error) {
    log('阶段失败：'+error.message)
    process.exitCode=1
  }
}
