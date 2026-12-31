// 临时密钥只在内存中可见，验收签名和拒绝修改过的清单及安装文件。
import {test} from 'node:test'
import assert from 'node:assert/strict'
import {generateKeyPairSync} from 'node:crypto'
import {mkdtempSync,writeFileSync,appendFileSync,rmSync,readFileSync} from 'node:fs'
import {join} from 'node:path'
import {tmpdir} from 'node:os'
// 直接验证用于发布的签名与复核逻辑。
import {sign,verify} from '../sign.mjs'

test('签名同时绑定清单、应用和版本',t=>{
  const root=mkdtempSync(join(tmpdir(),'verify-'))
  t.after(()=>rmSync(root,{recursive:true,force:true}))
  const {privateKey,publicKey}=generateKeyPairSync('ed25519')
  const meta={tag:'v2.31',number:231,release:'local-v2.31-b231'}
  const key=publicKey.export({type:'spki',format:'der'}).subarray(-32).toString('base64')
  const zip=join(root,'VoiceInk.zip')
  const feed=join(root,'appcast.xml')
  writeFileSync(zip,'test data')
  sign(root,meta,privateKey.export({type:'pkcs8',format:'der'}).subarray(-32).toString('base64'))
  verify(root,meta,key)
  assert.throws(()=>verify(root,{...meta,number:230},key))
  const clean=readFileSync(feed)
  appendFileSync(feed,'changed')
  assert.throws(()=>verify(root,meta,key))
  writeFileSync(feed,clean)
  appendFileSync(zip,'changed')
  assert.throws(()=>verify(root,meta,key))
})
