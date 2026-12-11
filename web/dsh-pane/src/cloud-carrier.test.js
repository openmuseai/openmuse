import test from 'node:test'
import assert from 'node:assert/strict'
import {createCloudCarrierState} from './cloud-carrier.js'
test('late HTTP command snapshots cannot roll back newer SSE state or navigation',()=>{
 const carrier=createCloudCarrierState(),observed=[]
 const off=carrier.subscribe(s=>observed.push(s.revision))
 carrier.accept({revision:0,context:'a',records:[]})
 carrier.accept({revision:4,context:'a',records:['finished'],running:false})
 carrier.accept({revision:2,context:'a',records:['pending'],running:true})
 assert.equal(carrier.current.running,false);assert.deepEqual(carrier.current.records,['finished'])
 carrier.accept({revision:5,context:'b',records:[]})
 carrier.accept({revision:4,context:'a',records:['finished']})
 carrier.accept({revision:5,context:'b',records:['duplicate']})
 carrier.accept({revision:NaN,context:'bad'})
 assert.equal(carrier.current.context,'b');assert.deepEqual(observed,[0,4,5])
 off();carrier.accept({revision:6});assert.deepEqual(observed,[0,4,5])
})
