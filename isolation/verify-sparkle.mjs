// 在临时目录中验证 Sparkle 的签名拒绝、退出安装和立即重启。
// 输入为高版本 VoiceInk.app 和 Sparkle 2.11.2 的 bin 目录。只对副本签名，
// 本机只运行独立 ID 的合成宿主，托管 macOS Runner 才能运行高版本应用副本。
import assert from 'node:assert/strict'
import { execFile, execFileSync, spawnSync } from 'node:child_process'
import { generateKeyPairSync, randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'

assert.equal(process.argv.length, 4, '需要传入 VoiceInk.app 和 Sparkle bin 目录')
const source = realpathSync(process.argv[2])
const signTool = resolve(process.argv[3], 'sign_update')
const hosted = process.env.GITHUB_ACTIONS === 'true' &&
    process.env.RUNNER_ENVIRONMENT === 'github-hosted' && process.env.RUNNER_OS === 'macOS'
if (process.env.GITHUB_ACTIONS === 'true') assert.ok(hosted, '发布验收需要 GitHub 托管 macOS Runner')
const run = (program, ...args) => execFileSync(program, args, { encoding: 'utf8' }).trim()
const info = app => join(app, 'Contents/Info.plist')
const value = (plist, key) => run('plutil', '-extract', key, 'raw', '-o', '-', plist)
const framework = join(source, 'Contents/Frameworks/Sparkle.framework')
const version = value(info(source), 'CFBundleVersion')
assert.match(version, /^[1-9][0-9]*$/)
assert.equal(value(info(source), 'CFBundleExecutable'), 'VoiceInk')
assert.equal(value(info(source), 'CFBundleIdentifier'), 'com.prakashjoshipax.VoiceInk')
assert.equal(value(join(framework, 'Resources/Info.plist'), 'CFBundleShortVersionString'), '2.11.2')
run('codesign', '--verify', '--deep', '--strict', source)

const token = randomUUID()
const identifier = hosted ? value(info(source), 'CFBundleIdentifier') : 'org.voiceink.upgrade-test.' + token
const root = realpathSync(mkdtempSync(join(tmpdir(), 'VoiceInk-upgrade-')))
const installed = join(root, 'installed/VoiceInk.app')
const candidate = join(root, 'candidate/VoiceInk.app')
const probe = join(root, 'Probe')
const archive = join(root, 'VoiceInk.zip')
const feed = join(root, 'appcast.xml')
const requests = []

// 只在回环地址提供两个资源，记录真实 HTTP 请求。测试密钥永不进入目录或日志。
const server = createServer((request, response) => {
    const path = request.url.split('?')[0]
    const file = path === '/appcast.xml' ? feed : path === '/VoiceInk.zip' ? archive : null
    if (!file || !existsSync(file)) return response.writeHead(404).end()
    requests.push(path)
    const data = readFileSync(file)
    response.writeHead(200, {
        'Content-Length': data.length,
        'Content-Type': file === feed ? 'application/xml' : 'application/zip',
        'Cache-Control': 'no-store',
    })
    response.end(data)
})
server.listen(0, '127.0.0.1')
await once(server, 'listening')
const url = 'http://127.0.0.1:' + server.address().port
const keys = generateKeyPairSync('ed25519')
const pub = Buffer.from(keys.publicKey.export({ format: 'jwk' }).x, 'base64url').toString('base64')
function sign(path, privateKey) {
    const seed = Buffer.from(privateKey.export({ format: 'jwk' }).d, 'base64url').toString('base64')
    return execFileSync(signTool, ['--ed-key-file', '-', path], {
        input: seed + '\n', encoding: 'utf8',
    }).trim()
}

// 合成宿主使用候选应用内的真实框架及更新安全配置。只有最终托管测试会
// 保留正式入口，公钥和签名只替换在测试副本上。
function prepare(app, build, useProduct) {
    if (useProduct) {
        run('ditto', source, app)
    } else {
        mkdirSync(join(app, 'Contents/MacOS'), { recursive: true })
        run('ditto', probe, join(app, 'Contents/MacOS/VoiceInk'))
        run('ditto', framework, join(app, 'Contents/Frameworks/Sparkle.framework'))
        run('ditto', info(source), info(app))
        for (const [key, text] of Object.entries({
            CFBundleVersion: build, CFBundleIdentifier: identifier, ProbeDirectory: root,
            ProbeToken: token, SUFeedURL: url + '/appcast.xml',
        })) run('plutil', '-replace', key, '-string', text, info(app))
        run('plutil', '-remove', 'CFBundleDocumentTypes', info(app))
        run('plutil', '-replace', 'LSUIElement', '-bool', 'YES', info(app))
    }
    run('plutil', '-replace', 'SUPublicEDKey', '-string', pub, info(app))
    const options = useProduct ? ['--preserve-metadata=entitlements,flags,runtime'] : []
    run('codesign', '--force', '--sign', '-', ...options, app)
    run('codesign', '--verify', '--deep', '--strict', app)
}

function publish(build, signingKey) {
    const enclosure = sign(archive, signingKey)
    assert.match(enclosure, /^sparkle:edSignature="[^"]+" length="[0-9]+"$/)
    writeFileSync(feed, `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><title>VoiceInk</title><sparkle:bundleIdentifier>${identifier}</sparkle:bundleIdentifier>
<item><title>${build}</title><sparkle:version>${build}</sparkle:version>
<enclosure url="${url}/VoiceInk.zip" ${enclosure} type="application/octet-stream"/>
</item></channel></rss>\n`)
    sign(feed, keys.privateKey)
}

// 只等待期望的状态变化。失败或超时时停止，无自动重试安装。
async function waitFor(description, ready) {
    const end = Date.now() + 60000
    while (Date.now() < end) {
        if (ready()) return
        await delay(250)
    }
    throw Error('超时，未观察到' + description)
}

async function check(scenario, expected, downloaded) {
    requests.length = 0
    rmSync(join(root, 'result'), { force: true })
    await promisify(execFile)(join(installed, 'Contents/MacOS/VoiceInk'), [scenario], { timeout: 90000 })
    assert.equal(readFileSync(join(root, 'result'), 'utf8'), expected)
    assert.ok(requests.includes('/appcast.xml'), '未请求更新源')
    assert.equal(requests.includes('/VoiceInk.zip'), downloaded)
    // Sparkle 会按应用 ID 查询上次安装。等待本轮助手退出，避免把上次的
    // 失败安装误判为需要恢复的更新，导致下一轮没有查询自己的更新源。
    for (const role of ['progress', 'updater']) {
        const label = identifier + '-sparkle-' + role
        await waitFor(label + ' 退出', () => {
            const { status, stderr } = spawnSync('launchctl', ['list', label], { encoding: 'utf8' })
            if (status === 113) return true
            assert.equal(status, 0, stderr)
            return false
        })
    }
    if (expected === 'rejected') {
        assert.equal(value(info(installed), 'CFBundleVersion'), '0.0.1')
        run('codesign', '--verify', '--deep', '--strict', installed)
    }
    console.log('通过', scenario)
}

try {
    const hostSource = fileURLToPath(new URL('Probe.m', import.meta.url))
    const headers = resolve(process.argv[3], '../Sparkle.xcframework/macos-arm64_x86_64')
    run('xcrun', 'clang', '-fobjc-arc', '-framework', 'AppKit', '-F', headers, '-framework', 'Sparkle',
        '-Wl,-rpath,@executable_path/../Frameworks',
        '-Wl,-rpath,@executable_path/installed/VoiceInk.app/Contents/Frameworks', hostSource, '-o', probe)
    prepare(installed, '0.0.1', false)
    prepare(candidate, '0.0.2', false)
    run('ditto', '-c', '-k', '--keepParent', candidate, archive)

    // 签名后的 XML 被修改时应在下载前拒绝。另一把私钥签包时即使源可信也应拒绝。
    publish('0.0.2', keys.privateKey)
    writeFileSync(feed, readFileSync(feed, 'utf8').replace('<title>VoiceInk', '<title>Changed'))
    await check('tampered-feed', 'rejected', false)
    publish('0.0.2', generateKeyPairSync('ed25519').privateKey)
    await check('wrong-key', 'rejected', true)

    publish('0.0.2', keys.privateKey)
    const original = readFileSync(archive)
    const tampered = Buffer.from(original)
    tampered[32] ^= 1
    writeFileSync(archive, tampered)
    await check('tampered-zip', 'rejected', true)
    writeFileSync(archive, original)

    // 先让 Sparkle 在正常退出后替换应用，再由新宿主发起立即重启。
    await check('quit', 'quit', true)
    await waitFor('退出后安装', () => existsSync(info(installed)) && value(info(installed), 'CFBundleVersion') === '0.0.2')
    run('codesign', '--verify', '--deep', '--strict', installed)
    rmSync(candidate, { recursive: true })
    rmSync(archive)
    prepare(candidate, version, hosted)
    run('ditto', '-c', '-k', '--keepParent', candidate, archive)
    publish(version, keys.privateKey)
    await check('restart', 'restart', true)
    await waitFor('新版本重启', () => run(probe, 'status', installed) === 'ready')
    assert.equal(value(info(installed), 'CFBundleVersion'), version)
    assert.equal(value(info(installed), 'SUPublicEDKey'), pub)
    run('codesign', '--verify', '--deep', '--strict', installed)
    assert.equal(run('defaults', 'read', identifier, 'UpgradeProbeToken'), token)
    if (!hosted) assert.equal(readFileSync(join(root, 'relaunched'), 'utf8'), token)
    assert.equal(run(probe, 'finish', installed), 'ready')
    await waitFor('测试应用退出', () => run(probe, 'status', installed) === 'absent')
    console.log('升级及合成偏好保留通过', hosted ? '托管应用副本' : '本机独立宿主')
} finally {
    server.close()
    if (!hosted && existsSync(join(root, 'started'))) run('defaults', 'delete', identifier)
    rmSync(root, { recursive: true, force: true })
}
