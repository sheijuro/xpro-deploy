"""Optional offline UI smoke test. Pass the pinned ECharts file as argv[1]."""
import hashlib
import json
import sys
from pathlib import Path
from playwright.sync_api import sync_playwright

script = (Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
def asset(kind):
    return script.split("<<'DASH_"+kind+"' || return 1\n")[1].split('\nDASH_'+kind)[0]

charts = Path(sys.argv[1]).read_bytes()
assert hashlib.sha256(charts).hexdigest() == 'bf4a223524e40b77c304bec67e1222cf551f14880cf42c69dc046558e11c07b1'
assets = {'style.css': ('text/css',asset('CSS')), 'app.js': ('text/javascript',asset('JS')),
          'echarts-5.6.0.min.js': ('text/javascript',charts)}
csp = script.split('add_header Content-Security-Policy "')[1].split('" always')[0]
with sync_playwright() as pw:
    browser = pw.chromium.launch(channel='msedge',headless=True)
    for width in (360, 1440):
        page = browser.new_page(viewport={'width':width,'height':800})
        page.set_default_timeout(4000)
        errors, calls = [], []
        empty=False
        page.on('pageerror', lambda err: errors.append(str(err)))
        def serve(route):
            req = route.request
            path = req.url.split('/')[-1]
            if path in assets:
                mime, data = assets[path]
                return route.fulfill(content_type=mime,body=data)
            if not path:
                return route.fulfill(content_type='text/html; charset=utf-8',body=asset('HTML'),
                                     headers={'Content-Security-Policy':csp})
            if '/api/' not in req.url:
                return route.abort()
            calls.append(path)
            if path == 'login':
                assert 'authorization' in req.headers
                return route.fulfill(json={'token':'test'})
            assert 'authorization' not in req.headers and req.headers['x-xpro-session']=='test'
            if path == 'summary' and empty:
                return route.fulfill(json=dict(online=True,now=1800000000,hours=[0]*720,count=0,
                    jails=[dict(name='sshd',current=0,total=0)],bans=[]))
            if path == 'summary':
                return route.fulfill(json=dict(online=True,now=1800000000,hours=[1]*720,count=24,
                    jails=[dict(name='sshd',current=1,total=80)],bans=[['192.0.2.'+str(i),'sshd',1799999000,3] for i in range(1,106)]))
            return route.fulfill(json={'ok':True})
        page.route('**/*',serve)
        page.goto('https://test.invalid/secret/')
        def layout():
            assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
        layout()
        if len(sys.argv)>2:
            page.screenshot(path=str(Path(sys.argv[2])/f'login-{width}.png'))
        assert page.evaluate('document.getAnimations().length')==2
        print('frames in 1s',page.evaluate('''()=>new Promise(done=>{
          const start=performance.now();let frames=0;
          function step(t){if(t-start>=1000)done(frames);else{frames++;requestAnimationFrame(step)}}
          requestAnimationFrame(step)
        })'''))
        assert not page.evaluate('!!window.echarts')
        page.emulate_media(reduced_motion='reduce')
        assert page.evaluate('document.getAnimations().length')==0
        page.fill('#user','admin')
        page.fill('#pass','example')
        page.press('#pass','Enter')
        page.wait_for_selector('#rows button')
        layout()
        if len(sys.argv)>2:
            page.wait_for_timeout(1100)
            page.screenshot(path=str(Path(sys.argv[2])/f'dashboard-{width}.png'),full_page=True)
        page.click('#lang')
        page.click('#refresh')
        page.select_option('#period','168')
        page.click('#jails button')
        assert page.locator('#rows tr').count()==51
        page.click('#next')
        page.click('#next')
        assert page.locator('#rows tr').count()==6
        layout()
        page.click('#prev')
        page.fill('#search','127')
        assert not page.locator('#rows button').count()
        page.fill('#search','')
        page.get_by_text('Unban',exact=True).first.click()
        page.click('#cancel')
        page.locator('#rows button').last.click()
        page.click('#confirm')
        page.wait_for_selector('#modal',state='hidden')
        empty=True
        page.click('#refresh')
        page.wait_for_function('''()=>document.querySelectorAll('#rows button').length===0''')
        pie=page.evaluate('''()=>echarts.getInstanceByDom(document.getElementById('pie')).getOption()''')
        assert pie['title'][0]['text']=='0' and pie['series'][0]['silent']
        assert pie['series'][0]['data'][0]['itemStyle']['color']=='#29292c'
        layout()
        page.click('#logout')
        page.wait_for_selector('#login')
        assert 'logout' in calls and 'unban' in calls and not errors,(calls,errors)
        print(width,calls)
        page.close()
    browser.close()

