// 在本地临时 Git 仓库中验证上游分叉和同版修订，不触碰线上引用。
import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {execFileSync} from 'node:child_process'
// 测试正式发布所用的合并和版本选择逻辑。
import {mergeCandidate, planVersion} from '../release.mjs'

test('版本递增、同版修订、重入和移动标签', () => {
  const source = {tag:'v2.31', upstream:'up', commit:'abc', build:231}
  assert.equal(planVersion(source, []).number,231)
  const history = [{...source,number:234}]
  assert.equal(planVersion(source,history),null)
  assert.equal(planVersion({...source,commit:'def'},history).number,235)
  assert.throws(()=>planVersion({...source,upstream:'moved'},history))
  assert.throws(()=>planVersion({...source,tag:'v2.29'},history))
})

test('候选合并保留双方历史，冲突时原分支不变', t => {
  const dir=mkdtempSync(join(tmpdir(),'voiceink-merge-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const git=(...args)=>execFileSync('git',args,{cwd:dir,encoding:'utf8'}).trim()
  git('init','-q','-b','main')
  git('config','user.name','Test')
  git('config','user.email','test@example.invalid')
  function add(file,text) {
    writeFileSync(join(dir,file),text)
    git('add',file)
    git('commit','-qm',text)
    return git('rev-parse','HEAD')
  }
  add('a','base')
  git('switch','-qc','gduniverse')
  const current=add('a','local')
  git('switch','-q','main')
  const tag=add('b','official')
  const head=mergeCandidate(dir,current,tag,'v2.32')
  assert.equal(git('show',head+':a'),'local')
  assert.equal(git('show',head+':b'),'official')
  assert.equal(mergeCandidate(dir,head,tag,'v2.32'),head)
  assert.throws(()=>mergeCandidate(dir,current,add('a','upstream'),'v2.33'),/v2.33.*a/s)
  assert.equal(git('rev-parse','gduniverse'),current)
})

test('只更新首页与修改说明不应要求用户下载同一应用',async t=>{
  const {onlyDocumentation}=await import('../release.mjs')
  const dir=mkdtempSync(join(tmpdir(),'voiceink-docs-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const git=(...args)=>execFileSync('git',args,{cwd:dir,encoding:'utf8'}).trim()
  git('init','-q','-b','gduniverse')
  git('config','user.name','Test')
  git('config','user.email','test@example.invalid')
  for(const file of ['VoiceInk.swift','FORK.md','README.md','Update.swift']) {
    writeFileSync(join(dir,file),file)
    git('add',file)
    git('commit','-qm',file)
  }
  assert.equal(onlyDocumentation(dir,'HEAD~3','HEAD~1'),true)
  assert.equal(onlyDocumentation(dir,'HEAD~3','HEAD'),false)
})
