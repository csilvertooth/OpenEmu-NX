#!/usr/bin/env python3
# Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
"""Finite real-GNS rollback checks. Never changes system networking or an open app."""
import argparse,json,os,subprocess,time,urllib.request
from pathlib import Path
PROFILES={"baseline":dict(lag_ms=0,loss_percent=0),"latency-jitter":dict(lag_ms=50,jitter_ms=8,jitter_max_ms=20,loss_percent=1,both_directions=True),"stress":dict(lag_ms=100,jitter_ms=12,jitter_max_ms=35,loss_percent=2,both_directions=True)}
def request(base,path,body=None,token="",method=None):
    r=urllib.request.Request(base+path,data=None if body is None else json.dumps(body).encode(),method=method,headers={"Content-Type":"application/json","Authorization":"Bearer "+token})
    with urllib.request.urlopen(r,timeout=10) as f:return json.load(f)
def main():
    p=argparse.ArgumentParser(description=__doc__)
    for name in ("helper","identity","rom","trace","output"):p.add_argument("--"+name,type=Path,required=True)
    p.add_argument("--endpoint",required=True);p.add_argument("--frames",type=int,default=600);p.add_argument("--profile",choices=list(PROFILES)+["all"],default="all")
    a=p.parse_args();assert 60<=a.frames<=3600 and a.frames%60==0
    repo=Path(__file__).resolve().parents[2];out=a.output.resolve();assert not out.is_relative_to(repo),"Test artifacts must stay outside the checkout"
    out.mkdir(parents=True,exist_ok=False);os.chmod(out,0o700)
    raw=subprocess.check_output([str(a.identity.resolve()),str(a.rom.resolve())],stderr=subprocess.DEVNULL,text=True)
    compat=json.loads(raw.splitlines()[-1]);summary=[]
    for name in PROFILES if a.profile=="all" else [a.profile]:
        room=request(a.endpoint,"/v1/rooms",dict(username="NX test host",title="Private finite validation",visibility="unlisted",allow_spectators=False,compatibility=compat))
        rid=room["room"]["id"];owner=room["owner_token"];processes=[];logs=[];guest=None
        try:
            guest=request(a.endpoint,"/v1/join",dict(username="NX test guest",compatibility=compat,invite_code=room["room"]["invite_code"],role="player"));tokens=[owner,guest["member_token"]]
            for i,token in enumerate(tokens):
                log=(out/(name+f"-{i}.log")).open("w");logs.append(log)
                cfg=dict(endpoint=a.endpoint,room_id=rid,token=token,rom=str(a.rom.resolve()),trace=str(a.trace.resolve()),headless=True,rollback=True,frames=a.frames,report=str(out/(name+f"-{i}.json")),display_period_ns=16683333,local_test_mode=a.endpoint.startswith("http://127.0.0.1:"))
                if i==0:cfg["test_network"]=PROFILES[name]
                proc=subprocess.Popen([str(a.helper.resolve())],stdin=subprocess.PIPE,stdout=log,stderr=subprocess.STDOUT,text=True);processes.append(proc);proc.stdin.write(json.dumps(cfg)+"\n");proc.stdin.close()
            codes=[x.wait(timeout=a.frames/59+90) for x in processes]
            reports=[json.loads((out/(name+f"-{i}.json")).read_text()) for i in range(2)]
            assert codes==[0,0] and all(r.get("result")=="PASS" and r["frames"]==a.frames for r in reports),(name,codes,[r.get("error") for r in reports])
            assert reports[0]["state_sha256"]==reports[1]["state_sha256"],"Final states differ"
            hashes=[]
            for i in range(2):
                hashes.append([line.strip() for line in (out/(name+f"-{i}.json.hashes")).read_text().splitlines() if " state " in line])
            assert hashes[0]==hashes[1] and len(hashes[0])==a.frames//60,"Checkpoint comparison failed"
            result=dict(case=name,result="PASS",matching_checkpoints=len(hashes[0]),peers=[r["performance"] for r in reports]);summary.append(result)
            print(json.dumps(dict(case=name,result="PASS",matching_checkpoints=len(hashes[0]),rtt_ms=[r["performance"]["rtt_ms"] for r in reports],rollback_depth=[r["performance"]["maximum_rollback_depth"] for r in reports])),flush=True)
        finally:
            for proc in processes:
                if proc.poll() is None:proc.terminate();proc.wait(timeout=10)
            for log in logs:log.close()
            for i,token in enumerate([owner]+([guest["member_token"]] if guest else [])):
                try:request(a.endpoint,"/v1/rooms/"+rid+"/leave",{},token)
                except Exception:
                    try:request(a.endpoint,"/v1/rooms/"+rid+("" if i==0 else "/membership"),{},token,"DELETE")
                    except Exception:pass
    (out/"summary.json").write_text(json.dumps(summary,indent=2)+"\n")
if __name__=="__main__":main()
