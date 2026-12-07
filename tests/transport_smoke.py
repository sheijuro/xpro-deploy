"""Run with Python jq bindings. Test the actual jq filters embedded in Bash."""
from pathlib import Path
import json
import shutil
import subprocess

if not shutil.which('jq'):
    import jq

def evaluate(program, args, value):
    if shutil.which('jq'):
        cli = ['jq', '-c']
        for key, arg in args.items():
            cli.extend(('--argjson',key,json.dumps(arg)))
        return json.loads(subprocess.check_output(cli + [program],input=json.dumps(value),text=True))
    return jq.compile(program,args=args).input_value(value).first()

script = (Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
generate = script.split('build_stream() {')[1].split('--arg host "$MAIN_DOMAIN" \'')[1].split("')")[0]
keep = script.split('local keep_stream=n')[1].split('--arg sec "$V_SEC" \'')[1].split("' <<<")[0]
modify = script.split('local keep_stream=n')[1].split('--argjson old "$old_stream" \'')[1].split("' <<<")[0]
for net, sec in [('tcp','tls'),('tcp','reality'),('ws','none'),('grpc','none'),
                 ('grpc','reality'),('xhttp','none'),('xhttp','reality')]:
    args = dict(net=net,sec=sec,pp=sec!='none',host='web.example',path='route',mode='auto',
                r={'serverNames':['r.example']},tls={'serverName':'t.example'})
    obj = evaluate(generate,args,None)
    assert obj['network']==net and obj['security']==sec
    config = obj[net+'Settings']
    if net in ('ws','xhttp'):
        assert config['path']=='/route'
        assert config['host']==('web.example' if sec=='none' else '')
    if net=='grpc':
        assert config['serviceName']=='route'
    if net=='xhttp':
        assert config['mode']=='auto'
        if sec=='reality':
            assert obj['sockopt']['acceptProxyProtocol']
            for mode in ('packet-up','stream-up','stream-one'):
                assert evaluate(generate,dict(args,mode=mode),None)['xhttpSettings']['mode']==mode
        else:
            assert 'sockopt' not in obj
        for target in ('nginx','reality'):
            same = evaluate(keep,{'sec':target,'net':'xhttp'},obj)
            assert same == ((sec=='none')==(target=='nginx'))
        changed = evaluate(modify,{'old':obj},{'network':'xhttp','xhttpSettings':{'host':'new'}})
        assert changed['xhttpSettings']=={'host':'new','path':'/route'}
    print(net,sec,'OK')

assert evaluate(keep,{'sec':'tls','net':'tcp'},{'network':'raw','security':'tls'})
assert evaluate(keep,{'sec':'nginx','net':'ws'},{'network':'ws'})
assert not evaluate(keep,{'sec':'tls','net':'tcp'},{'network':'grpc','security':'tls'})
set_fingerprint = '.[$sec + "Settings"].settings.fingerprint=$fp'
assert set_fingerprint in script
before = {'network':'xhttp','security':'reality',
          'realitySettings':{'privateKey':'canary','settings':{'fingerprint':'firefox'}},
          'xhttpSettings':{'path':'/old','mode':'auto','extra':{'xmux':{'maxConcurrency':4}}},
          'externalProxy':[{'remark':'keep'}]}
after = evaluate(set_fingerprint,{'sec':'reality','fp':'chrome'},before)
assert after['realitySettings']['settings'].pop('fingerprint') == 'chrome'
before['realitySettings']['settings'].pop('fingerprint')
assert after == before
set_mode = '.xhttpSettings.mode=$mode'
assert set_mode in script
before['xhttpSettings']['mode'] = 'stream-up'
after = evaluate(set_mode,{'mode':'packet-up'},before)
assert after['xhttpSettings']['mode'] == 'packet-up'
before['xhttpSettings']['mode'] = 'packet-up'
assert after == before
