import {startGatewayFixture} from './gateway-fixture.mjs'
const fixture = await startGatewayFixture('http://127.0.0.1')
console.log(JSON.stringify({origin:fixture.origin}))
process.stdin.resume()
let closing=false
async function close(){if(closing)return;closing=true;await fixture.close();process.exit(0)}
process.stdin.on('end',close);process.on('SIGTERM',close)
