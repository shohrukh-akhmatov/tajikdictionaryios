const {readFileSync} = require('node:fs')
const {runInNewContext} = require('node:vm')
const assert = require('node:assert/strict')
const source = readFileSync(__dirname + '/public/index.html','utf8').split('<script>')[1].split('</script>')[0]
const event = {}, nodes = {}
const get = id => nodes[id] ??= { dataset:{}, addEventListener(){}, value:'30', close(){this.open=false}, showModal(){this.open=true}, focus(){} }
const document = {
  getElementById:get, documentElement:{dataset:{source:'preview'}},
  querySelector: get, querySelectorAll:()=>[],addEventListener:(name,fn)=>event[name]=fn
}
const location = new URL('https://board.example/')
const context = {document,location,navigator:{language:'en'},window:{addEventListener:(n,fn)=>event[n]=fn,scrollTo(){}},URL,setInterval(){},AbortSignal}
const exec = js=>runInNewContext(js,context)
const click = action=>event.click({target:{closest:()=>({dataset:{do:action}})}})
const now=Date.now(), valid={id:'abcdef',alias:'Snow Fox',language:'en',level:'A2',format:'classic',turnSeconds:30,created:now-1000,expires:now+90000,distance:2,status:'open'}
async function test(){
  await exec(source)
  assert.match(get('page').innerHTML,/Snow Falcon/)
  assert.match(get('page').innerHTML,/Golden Eagle/)
  assert.equal(exec('calls.length'),8)
  event.change({target:{id:'sort',value:'oldest'}})
  assert.ok(get('page').innerHTML.indexOf('River Otter')<get('page').innerHTML.indexOf('Snow Falcon'))
  event.change({target:{id:'sort',value:'closest'}})
  assert.ok(get('page').innerHTML.indexOf('River Otter')>get('page').innerHTML.indexOf('Snow Falcon'))
  click('more')
  assert.match(get('page').innerHTML,/Lunar Owl/)
  click('post');click('publish')
  assert.ok(exec('mine.expires-Date.now()>1799000'))
  click('mine');exec('tick()')
  assert.match(get('content').innerHTML,/Time left/)
  click('cancel')
  assert.equal(exec('mine'),null)
  click('accept-sample0');click('try')
  assert.match(get('content').innerHTML,/No match has started/)
  click('close');click('accept-sample0');exec('calls[0].expires=0;tick()')
  assert.match(get('popTitle').textContent,/expired/)
  click('close');click('champions');event.hashchange()
  assert.match(get('page').innerHTML,/Red Maple|Silver Pine/)
  for (const value of ['ru','tg','en']) {
    event.change({target:{id:'lang',value}})
    assert.equal(document.documentElement.lang,value)
    assert.doesNotMatch(get('page').innerHTML,/undefined/)
  }
  const bad=[{expires:now},{alias:'<img>'},{language:'ru'},{status:'reserved'},{id:'9"badid'},{level:'X1'}]
  context.rows=[...bad.map(extra=>({...valid,...extra})),valid,valid]
  assert.equal(exec('parseCalls({calls:rows},'+now+').length'),1)
  assert.equal(exec("parseAwards({weeks:[{week:'2026-12-14',winners:['<svg>']}]}).length"),0)
  location.hash='#board'
  document.documentElement.dataset.source='live'
  const endpoints=[]
  context.fetch=async (path,opts)=>{
    endpoints.push(path)
    if(path.includes('/calls')){
      assert.equal(opts.cache,'no-store')
      return {ok:true,json:async()=>({calls:[valid]})}
    }
    return {ok:true,json:async()=>({weeks:[{week:'2026-12-14',winners:['Bright Star']}]})}
  }
  await runInNewContext(source,{...context})
  assert.equal(endpoints.length,2)
  assert.match(get('page').innerHTML,/Snow Fox/)
  assert.match(get('page').innerHTML,/Bright Star/)
  assert.doesNotMatch(get('page').innerHTML,/Snow Falcon/)
  await runInNewContext(source,{...context,fetch:async()=>({ok:false,status:403})})
  assert.match(get('page').innerHTML,/eligibility/)
  assert.doesNotMatch(get('page').innerHTML,/Snow Fox|Snow Falcon/)
  console.log('PASS: preview, sort pages, posting, cancellation, review, expiry, weekly results, languages, feed filtering, authenticated data and denied access.')
}
test().catch(err=>{console.error(err.message.slice(0,700),err.stack.split('\n').slice(-5));process.exitCode=1})
