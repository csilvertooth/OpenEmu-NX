# Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
"""Isolated direct admission test; supply a legally owned ROM. Never writes user saves."""
import argparse, subprocess,json,socket,tempfile,time,pathlib
parser=argparse.ArgumentParser()
parser.add_argument('--helper',required=True)
parser.add_argument('--identity',required=True)
parser.add_argument('--rom',required=True)
args=parser.parse_args()
root=pathlib.Path(tempfile.mkdtemp(prefix='nx-direct-check-',dir='/private/tmp'))
rom=args.rom
raw=subprocess.check_output([args.identity,rom],text=True)
identity=json.loads(raw[raw.index('{'):])
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.bind(('127.0.0.1',0));port=s.getsockname()[1];s.close()
key="012-345"
base=dict(standalone=True,direct_port=port,direct_address='127.0.0.1',rom=rom,compatibility=identity,rollback=True,headless=True,frames=600,connection_key=key)
def launch(role,**extra):
 cfg=dict(base,player_name='Host Tester' if role=='host' else 'Guest Tester',standalone_role=role,report=str(root/(role+'.json')));cfg.update(extra)
 log=(root/(role+('-bad' if extra else '')+'.log')).open('w')
 p=subprocess.Popen([args.helper],stdin=subprocess.PIPE,stdout=log,stderr=log,text=True);p.stdin.write(json.dumps(cfg)+'\n');p.stdin.close();return p
host=launch('host',autosave_path=str(root/'host.emuxsave'));time.sleep(.5)
try:
 bad=launch('guest',connection_key="987654");bad.wait(timeout=15);assert bad.returncode!=0,'wrong key admitted'
 assert host.poll() is None,'unauthenticated guest killed host'
 guest=launch('guest',connection_key='012345');guest.wait(timeout=40);host.wait(timeout=15)
 a=json.loads((root/'host.json').read_text());b=json.loads((root/'guest.json').read_text())
 assert host.returncode==guest.returncode==0,(a,b)
 assert a['frames']==b['frames']==600,(a,b)
 assert a['state_sha256']==b['state_sha256'],'Final states differ'
 statuses=[report['performance']['connection_players'] for report in [a,b]]
 # One peer may observe the other's normal finite-test shutdown before writing its report.
 assert any('Players connected: 2/2' in players and 'Host Tester' in players and 'Guest Tester' in players for players in statuses),statuses
 for players in statuses:
  assert '012' not in players and '127.0.0.1' not in players,'Sharing details leaked into diagnostics'
 s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.bind(('0.0.0.0',port));s.close()
 print('PASS: lobby-free 600-frame session; wrong key rejected without stopping host; reports:',str(root))

finally:
 for p in [host,locals().get('guest'),locals().get('bad')]:
  if p and p.poll() is None:p.terminate();p.wait(timeout=10)
