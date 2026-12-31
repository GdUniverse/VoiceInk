// 在全新受信任进程中只签名 ZIP 字节和依据已核对版本生成的 XML，不加载应用或其脚本。
// 验证走独立的 Node 标准库公钥验证，同时核对分发地址、版本、长度和应用标识。
import {readFileSync, writeFileSync, statSync} from 'node:fs'
import {execFileSync} from 'node:child_process'
import {createPublicKey, verify as verifyBytes} from 'node:crypto'
import {join} from 'node:path'
import {fileURLToPath} from 'node:url'
import assert from 'node:assert/strict'

function download(meta) {
  assert.match(meta.tag,/^v\d+\.\d+(?:\.\d+)?$/)
  assert.ok(Number.isSafeInteger(meta.number) && meta.number>0)
  assert.equal(meta.release,`local-${meta.tag}-b${meta.number}`)
  return 'https://github.com/GdUniverse/VoiceInk/releases/download/'+meta.release+'/VoiceInk.zip'
}

// 只传标准输入，不在参数、异常或子进程环境中传递密钥。
export function sign(dir,meta,key) {
  const url=download(meta)
  const tool=process.env.SPARKLE_TOOL
  assert.ok(tool && key && Buffer.from(key,'base64').length===32,'签名配置无效')
  const apply=file=>execFileSync(tool,['--ed-key-file','-',join(dir,file)],{
    input:key,encoding:'utf8',env:{PATH:'/usr/bin:/bin',HOME:process.env.HOME}
  }).trim()
  const signature=apply('VoiceInk.zip')
  assert.match(signature,/^sparkle:edSignature="[A-Za-z0-9+/]+=+" length="\d+"$/)
  writeFileSync(join(dir,'appcast.xml'),`<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel>
<title>VoiceInk — GdUniverse Edition</title>
<sparkle:bundleIdentifier>com.prakashjoshipax.VoiceInk</sparkle:bundleIdentifier>
<item><title>${meta.release}</title>
<sparkle:version>${meta.number}</sparkle:version>
<sparkle:shortVersionString>${meta.tag.slice(1)}</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
<enclosure url="${url}" ${signature} type="application/octet-stream"/>
</item></channel></rss>`)
  apply('appcast.xml')
}

export function verify(dir,meta,raw) {
  const url=download(meta)
  const key=createPublicKey({format:'der',type:'spki',key:Buffer.concat([
    Buffer.from('302a300506032b6570032100','hex'),Buffer.from(raw,'base64')
  ])})
  const data=readFileSync(join(dir,'appcast.xml'))
  const xml=data.toString('utf8')
  const trailer=xml.match(/<!-- sparkle-signatures:\s+edSignature: (\S+)\s+length: (\d+)\s+-->\s*$/)
  assert.ok(trailer && Buffer.byteLength(xml.slice(0,trailer.index))===Number(trailer[2]),'清单长度无效')
  assert.ok(verifyBytes(null,data.subarray(0,Number(trailer[2])),key,Buffer.from(trailer[1],'base64')),'清单签名错误')
  assert.ok(xml.includes('<sparkle:bundleIdentifier>com.prakashjoshipax.VoiceInk</sparkle:bundleIdentifier>'))
  assert.ok(xml.includes(`<sparkle:version>${meta.number}</sparkle:version>`))
  assert.ok(xml.includes(`url="${url}"`))
  const zip=join(dir,'VoiceInk.zip')
  const length=xml.match(/length="(\d+)"/)
  const signature=xml.match(/sparkle:edSignature="([^"]+)"/)
  assert.equal(Number(length?.[1]),statSync(zip).size)
  assert.ok(signature && verifyBytes(null,readFileSync(zip),key,Buffer.from(signature[1],'base64')),'安装包签名错误')
}

if(process.argv[1]===fileURLToPath(import.meta.url)) {
  const meta=JSON.parse(readFileSync('candidate/meta.json'))
  const key=process.env.SPARKLE_EDDSA_KEY
  delete process.env.SPARKLE_EDDSA_KEY
  if(process.argv[2]==='sign') sign('out',meta,key)
  verify('out',meta,readFileSync('expected-key','utf8').trim())
}
