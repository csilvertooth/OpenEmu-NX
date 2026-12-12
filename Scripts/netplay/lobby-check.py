#!/usr/bin/env python3
# Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
"""Start a real local lobby process and verify a private two-client room lifecycle."""
import argparse
import concurrent.futures
import http.client
import json
from pathlib import Path
import secrets
import subprocess
import sys

p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--output',type=Path,required=True)
a=p.parse_args();a.output.mkdir(parents=True,exist_ok=False)
repo=Path(__file__).resolve().parents[2]
comp={'protocol':1,'profile':'snes9x-1.63-smk-ntsc-v1-abi1',
      'rom_sha256':'2ada8919688087be60a6a48cace8f877add60c45d2e5d09e2442faa55be62a49',
      'runtime_sha256':'a'*64,'initial_state_sha256':'b'*64}
# Compatibility values are service test fixtures, not a claim that a game ran.
proc=subprocess.Popen([sys.executable,'-B',str(repo/'Services/Lobby/lobby.py'),'--port','0'],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
try:
    startup=json.loads(proc.stdout.readline());port=int(startup['listening'].rsplit(':',1)[1])
    def req(method,path,data=None,token=''):
        conn=http.client.HTTPConnection('127.0.0.1',port,timeout=5)
        headers={'Content-Type':'application/json'}
        if token:headers['Authorization']='Bearer '+token
        try:
            conn.request(method,path,json.dumps(data) if data is not None else None,headers)
            response=conn.getresponse();return response.status,json.loads(response.read())
        finally:conn.close()
    secret=secrets.token_urlsafe(16)
    status,created=req('POST','/v1/rooms',{'username':'Chris','compatibility':comp,'password':secret,'allow_spectators':True,'spectator_limit':1})
    assert status==201;room=created['room'];owner=created['owner_token'];path='/v1/rooms/'+room['id']
    assert req('GET','/v1/rooms')[1]=={'rooms':[]}
    status,rotated=req('POST',path+'/invite',{},owner);assert status==200
    join={'username':'Friend','compatibility':comp,'invite_code':room['invite_code'],'password':secret}
    assert req('POST','/v1/join',join)[0]==404
    join['invite_code']=rotated['room']['invite_code']
    assert req('POST','/v1/join',dict(join,password='wrong'))[0]==403
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        results=list(pool.map(lambda _:req('POST','/v1/join',join),range(2)))
    assert sorted(status for status,_ in results)==[200,409]
    guest=next(result for status,result in results if status==200)['member_token']
    status,watcher=req('POST','/v1/join',dict(join,role='spectator'))
    assert status==200 and watcher['room']['occupancy']==2 and watcher['room']['spectators']==1
    wt=watcher['member_token']
    assert req('POST','/v1/join',dict(join,role='spectator'))[0]==409
    assert req('POST',path+'/invite',{},wt)[0]==403
    assert req('POST',path+'/settings',{'allow_spectators':False},owner)[0]==200
    assert req('GET',path,token=wt)[0]==401
    assert req('POST',path+'/heartbeat',{},owner)[1]['room']['occupancy']==2
    assert req('POST',path+'/heartbeat',{},guest)[0]==200
    assert req('DELETE',path,{},guest)[0]==403
    assert req('DELETE',path+'/membership',{},guest)[0]==200
    assert req('GET',path,token=guest)[0]==401
    assert req('POST',path+'/invite',{'enabled':False},owner)[0]==200
    assert req('GET',path,token=owner)[1]['room']['invite_code'] is None
    assert req('POST','/v1/join',join)[0]==404
    assert req('DELETE',path,{},owner)[0]==200
    assert req('GET',path,token=owner)[0]==404
    report={'result':'PASS','service':'loopback-only local lobby','checks':['unlisted room absent from directory','invite rotation invalidates old code','wrong password rejected','two concurrent HTTP joins reserve exactly one slot','spectator gets a separate password-protected slot','spectator cannot manage host invitations','host disables and revokes watchers','host and guest heartbeat','guest cannot close host room','guest leave invalidates token','invite revocation blocks joining','host close removes room'],'limitations':['No GNS signaling/TURN connection or actual game is started by this service smoke test.','OpenEmu Network Play menu remains a separate implementation task.','Hosted deployment and TLS service adapter are deferred.']}
finally:
    proc.terminate()
    stdout,stderr=proc.communicate(timeout=5)
    assert not stderr, 'service emitted unexpected diagnostics'
    assert not stdout.strip(), 'service emitted unexpected access logs'
(a.output/'report.json').write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report))
