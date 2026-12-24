"""Run from the repo root with Python Playwright and Edge. No account or network required."""
from playwright.sync_api import sync_playwright
from pathlib import Path
import re
d=Path('submodules/TelegramUI/Sources')
def scripts(name):
 return re.findall(r'#"""(.*?)"""#',(d/('PawlyGramClips'+name+'.swift')).read_text(encoding='utf8'),re.S)
events,cmd=scripts("Social")
observe,scan=scripts('Discovery')
liked=scripts('Session')[0]
with sync_playwright() as pw:
 br=pw.chromium.launch(channel='msedge',headless=True,args=['--mute-audio'])
 p=br.new_page(service_workers='block')
 p.add_init_script(events)
 p.add_init_script(observe)
 vid='1234567890123456789'
 profile='/@example'
 post=profile+'/video/'+vid
 base='https://www.tiktok.com'
 def route(r):
  if r.request.resource_type=='document':
   r.fulfill(content_type='text/html',body='<html><body></body></html>');return
  obj={'status_code':0}
  if '/comment/' in r.request.url:
   obj.update(comments=[{'cid':'1','text':'one','user':{'nickname':'sample'}}],comment={'cid':'2','text':'reply','user':{'nickname':'sample'}})
  if '/item_list/' in r.request.url:obj.update(itemList=[dict(id=vid,video={},author={'uniqueId':'example'})])
  r.fulfill(json=obj)
 p.route('**/*',route)
 def go(path,html):
  p.goto(base+path)
  p.evaluate('(html)=>{document.body.innerHTML=html}',html)
 def run(op,desired=True):
  args=dict(path=profile if op=='follow' else post,postId=vid,author='example',op=op,desired=desired,body='reply')
  return p.evaluate('async ({path,postId,author,op,desired,body})=>{'+cmd+'}',args)
 go(post,'<button aria-label="Поставить лайк Лайки: 95K" aria-pressed="false">95K</button>')
 p.evaluate("""()=>{document.querySelector('button').onclick=function(){
 let next=this.ariaPressed!=='true';this.ariaPressed=String(next);
 fetch('/api/commit/item/digg/?aweme_id=1234567890123456789&type='+(next?1:0))
 }}""")
 assert run('like')=={'value':True,'changed':True}
 assert run('like')=={'value':True}
 assert run('like',False)=={'value':False,'changed':True}
 print('like, idempotency, unlike passed')
 p.evaluate("""async()=>{await fetch('/api/commit/item/digg/?aweme_id=9999999999999999999&type=1')}""")
 p.wait_for_timeout(60)
 assert p.evaluate("window.__dgCount('/api/commit/item/digg:1')")==1
 p.route('**/api/commit/item/digg/**',lambda r:r.fulfill(json={'status_code':1001}))
 p.evaluate("fetch('/api/commit/item/digg/?aweme_id=1234567890123456789&type=1')")
 p.wait_for_timeout(60)
 assert p.evaluate("window.__dgCount('/api/commit/item/digg:1')")==1
 print('wrong post and failed API response ignored')
 go(profile,'<button data-e2e="follow-button">Подписаться</button>')
 p.evaluate("""()=>{document.querySelector('button').onclick=function(){
 const next=this.innerText==='Подписаться';this.innerText=next?'Вы подписаны':'Подписаться';
 fetch('/api/commit/follow/user/?type='+(next?1:0))
 }}""")
 assert run('follow')=={'value':True}
 assert run('follow',False)=={'value':False}
 print('follow/unfollow passed')
 for desired in [True,False]:
  go(post,'<button aria-label="Поделиться видео">share</button><div role="dialog"><div><span>'+('Репост' if desired else 'Удалить репост')+'</span></div><div>Copy</div></div>')
  p.evaluate("""action=>{document.querySelector('div[role=dialog]').onclick=()=>fetch('/tiktok/v1/upvote/'+action+'?item_id=1234567890123456789')}""",'publish' if desired else 'delete')
  result=run('repost',desired);assert result=={'ok':True},result
 print('repost/unrepost passed')
 go(post,'<button>Комментарии</button><div id="box"></div>')
 p.evaluate("""()=>{document.querySelector('button').onclick=()=>{
 document.getElementById('box').innerHTML='<div data-e2e="comment-input"><div contenteditable="true" style="height:25px"></div></div><button data-e2e="comment-post">Отправить</button>'
 document.querySelector('[data-e2e="comment-post"]').onclick=()=>fetch('/api/comment/publish/')
 fetch('/api/comment/list/?aweme_id=1234567890123456789')
 }}""")
 assert len(run('comments')['rows'])==1
 r=run('send');assert r['rows'][0]['own'] and len(r['rows'])==2,r
 print('comments, send and order passed')
 go(post,'<div id="captcha-verify-container-main-page">test</div>')
 assert 'проверка' in run('comments')['error']
 go('/foryou','<a href="/@other/video/2345678901234567890"></a>')
 p.evaluate("fetch('/api/recommend/item_list/').then(r=>r.json())");p.wait_for_timeout(70)
 assert p.evaluate(scan)['paths']==[]
 p.evaluate("""()=>{document.body.innerHTML='<a data-e2e="nav-profile" href="/@example">profile</a>'}""")
 assert p.evaluate(scan)['paths']==[post]
 assert p.evaluate(scan)['flags'][vid]['liked'] is False
 p.reload()
 p.evaluate("fetch('/api/recommend/item_list/?user_is_login=false').then(r=>r.json())")
 p.wait_for_timeout(60)
 assert not p.evaluate('window.__pawlygramPostPaths()')
 go(profile,'<button role="tab">Лайкнул(-а)</button>')
 p.evaluate("()=>{document.querySelector('button').onclick=()=>fetch('/api/favorite/item_list/')}")
 p.evaluate(liked);p.wait_for_timeout(120)
 assert p.evaluate(liked)['paths']==[post]
 print('captcha, guest, For You and liked passed')
 br.close()
