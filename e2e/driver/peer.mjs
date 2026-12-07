// The second crypto device of the E2EE flow (#83). Signs in as the peer, then
// answers every "e2ee ping <marker>" the app sends in the encrypted room with
// an encrypted "e2ee pong <marker>". The app's message decrypts only if the app
// shared its room key with this device, and the answer shows in the app only
// if the app decrypts this device's message.
//
//   node e2e/driver/peer.mjs <homeserver> <user> <password> <room id>
//
// Prints "peer ready" once it listens; signs out on SIGTERM or SIGINT.
import { ClientEvent, MatrixEventEvent, createClient } from 'matrix-js-sdk'
import { logger } from 'matrix-js-sdk/lib/logger.js'

logger.setLevel('warn')
console.debug = () => {}
console.info = () => {}

const [homeserver, user, password, roomId] = process.argv.slice(2)
if (!homeserver || !user || !password || !roomId) {
  console.error('usage: peer.mjs <homeserver> <user> <password> <room id>')
  process.exit(2)
}

async function call(method, path, token, body) {
  const response = await fetch(homeserver + '/_matrix/client/v3' + path, {
    method,
    headers: {
      'content-type': 'application/json',
      ...(token && { authorization: `Bearer ${token}` })
    },
    body: body && JSON.stringify(body)
  })
  const json = await response.json()
  if (!response.ok) throw new Error(`${path}: ${response.status} ${json.errcode ?? ''}`)
  return json
}

const login = await call('POST', '/login', null, {
  type: 'm.login.password',
  identifier: { type: 'm.id.user', user },
  password,
  initial_device_display_name: 'E2E crypto peer'
})

const client = createClient({
  baseUrl: homeserver,
  userId: login.user_id,
  deviceId: login.device_id,
  accessToken: login.access_token
})
await client.initRustCrypto({ useIndexedDB: false })

let stopping = false
async function stop() {
  if (stopping) return
  stopping = true
  client.stopClient()
  await call('POST', '/logout', login.access_token, {}).catch(() => {})
  process.exit(0)
}
process.on('SIGTERM', stop)
process.on('SIGINT', stop)

const startedAt = Date.now()
const answered = new Set()

client.on(MatrixEventEvent.Decrypted, async event => {
  if (event.getRoomId() !== roomId || event.getSender() === login.user_id) return
  if (event.isDecryptionFailure()) {
    console.log(`could not decrypt ${event.getId()}`)
    return
  }
  if (event.getType() !== 'm.room.message' || event.getTs() < startedAt) return
  const match = /^e2ee ping (\S+)$/.exec(event.getContent().body ?? '')
  if (!match || answered.has(match[1])) return
  answered.add(match[1])
  console.log(`decrypted ping ${match[1]}`)
  try {
    await client.sendTextMessage(roomId, `e2ee pong ${match[1]}`)
    console.log(`sent pong ${match[1]}`)
  } catch (error) {
    console.error(`pong ${match[1]} failed: ${error.name}`)
  }
})

const synced = new Promise(resolve => {
  client.on(ClientEvent.Sync, state => {
    if (state === 'PREPARED') resolve()
  })
})
await client.startClient({ initialSyncLimit: 1 })
await synced
if (!client.getRoom(roomId)?.hasEncryptionStateEvent()) {
  console.error(`${roomId} is not an encrypted room the peer is in`)
  await stop()
}
console.log('peer ready')
