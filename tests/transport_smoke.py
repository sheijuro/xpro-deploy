"""Run with Python jq bindings. Test the actual jq filters embedded in Bash."""
from pathlib import Path
import jq

script = (Path(__file__).resolve().parents[1]/'xpro.sh').read_text(encoding='utf8')
generate = script.split('build_stream() {')[1].split('--arg host "$MAIN_DOMAIN" \'')[1].split("')")[0]
keep = script.split('local keep_xhttp=n')[1].split('--arg sec "$V_SEC" \'')[1].split("' <<<")[0]
modify = script.split('local keep_xhttp=n')[1].split('--argjson old "$old_stream" \'')[1].split("' <<<")[0]
for net, sec in [('tcp','tls'),('tcp','reality'),('ws','none'),('grpc','none'),
                 ('grpc','reality'),('xhttp','none'),('xhttp','reality')]:
    args = dict(net=net,sec=sec,pp=sec!='none',host='web.example',path='route',
                r={'serverNames':['r.example']},tls={'serverName':'t.example'})
    obj = jq.compile(generate,args=args).input_value(None).first()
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
        else:
            assert 'sockopt' not in obj
        for target in ('nginx','reality'):
            same = jq.compile(keep,args={'sec':target}).input_value(obj).first()
            assert same == ((sec=='none')==(target=='nginx'))
        changed = jq.compile(modify,args={'old':obj}).input_value({'network':'xhttp','xhttpSettings':{'host':'new'}}).first()
        assert changed['xhttpSettings']=={'host':'new','path':'/route'}
    print(net,sec,'OK')

