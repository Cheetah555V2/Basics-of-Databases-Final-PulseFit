import sys, os; sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from D4_race import *
import collections
cur.execute("""select m.member_id, ms.membership_id, pp.plan_type, ms.classes_left
 from member m join lateral (select * from membership x where x.member_id=m.member_id and x.starts_on<=%s and x.ends_on>=%s order by x.membership_id limit 1) ms on true
 join membership_plan pp on pp.plan_id=ms.plan_id order by m.member_id""",(TOM,TOM))
ALL=cur.fetchall()
UNL=[r for r in ALL if r[2]!='class_pack']
PCK=[r for r in ALL if r[2]=='class_pack' and r[3]>=1]
print("pool: unlimited",len(UNL),"packs",len(PCK),file=sys.stderr)
runno=[0]
def new_session(cap=30):
    runno[0]+=1; n=runno[0]
    cur.execute("""insert into class_session(location_id,class_type_id,trainer_id,starts_at,ends_at,capacity)
      values (1,1,(select trainer_id from trainer order by trainer_id offset %s limit 1),
      (%s::timestamp at time zone 'Asia/Dubai')+ (%s * interval '1 minute'), (%s::timestamp at time zone 'Asia/Dubai')+ (%s * interval '1 minute')+interval '5 minutes', %s) returning class_session_id""",(n%16,TOM,n,TOM,n,cap))
    return cur.fetchone()[0]
def snapshot(ms_ids):
    cur.execute("select membership_id,classes_left from membership where membership_id=any(%s)",(list(ms_ids),)); return dict(cur.fetchall())
def restore(snap):
    for k,v in snap.items():
        if v is not None: cur.execute("update membership set classes_left=%s where membership_id=%s",(v,k))
def cleanup(sessions):
    cur.execute("delete from booking where class_session_id=any(%s)",(sessions,)); cur.execute("delete from class_session where class_session_id=any(%s)",(sessions,))
def tally(res): 
    c=collections.Counter(r[0] for r in res); return dict(c)
def check_session(s):
    cur.execute("select booked_count,capacity,(select count(*) from booking where class_session_id=%s and status in ('booked','attended','no_show')) from class_session where class_session_id=%s",(s,s))
    return cur.fetchone()

out=[]
def S1(v):
    runno[0]=0
    import random
    members=random.sample(UNL,60)+random.sample(PCK,40)
    s=new_session(30); snap=snapshot([m[1] for m in members])
    jobs=[(s,m[0],m[1],m[2]=='class_pack') for m in members]
    random.shuffle(jobs)
    res,lat,el=run_attempts(v,jobs)
    bc,cap,real=check_session(s)
    cur.execute("select sum(%s::int) from (select 1) x",(0,))
    after=snapshot(snap.keys()); dec=sum(snap[k]-after[k] for k in snap if snap[k] is not None)
    ok_pack=sum(1 for j,r in zip(jobs,res) if j[3] and r[0]=='ok')
    ok=sum(1 for r in res if r[0]=='ok')
    row=dict(v=v,sc='S1',ok=ok,tally=tally(res),booked_count=bc,real_rows=real,cap=cap,pack_dec=dec,ok_pack=ok_pack,
             retries=sum(r[1] for r in res),p95=round(pct(lat,95)),max=round(max(lat)))
    restore(snap); cleanup([s]); return row
def S2(v):
    runno[0]=0
    m=random.choice(PCK); ms=m[1]; snap=snapshot([ms]); cur.execute("update membership set classes_left=1 where membership_id=%s",(ms,))
    ss=[new_session(30) for _ in range(20)]
    jobs=[(s,m[0],ms,True) for s in ss]
    res,lat,el=run_attempts(v,jobs)
    cur.execute("select classes_left from membership where membership_id=%s",(ms,)); left=cur.fetchone()[0]
    cur.execute("select count(*) from booking where member_id=%s and class_session_id=any(%s)",(m[0],ss)); real=cur.fetchone()[0]
    row=dict(v=v,sc='S2',ok=sum(1 for r in res if r[0]=='ok'),tally=tally(res),classes_left_after=left,real_rows=real,retries=sum(r[1] for r in res),p95=round(pct(lat,95)))
    restore(snap); cleanup(ss); return row
def S3(v):
    runno[0]=0
    m=random.choice(UNL); s=new_session(30)
    jobs=[(s,m[0],m[1],False)]*10
    res,lat,el=run_attempts(v,jobs)
    bc,cap,real=check_session(s)
    cur.execute("select count(*) from booking where class_session_id=%s and member_id=%s",(s,m[0])); rows=cur.fetchone()[0]
    row=dict(v=v,sc='S3',ok=sum(1 for r in res if r[0]=='ok'),tally=tally(res),booked_count=bc,member_rows=rows,retries=sum(r[1] for r in res))
    cleanup([s]); return row
def S4(v):
    runno[0]=0
    members=random.sample(UNL,150); s=new_session(30)
    jobs=[(s,m[0],m[1],False) for m in members]
    res,lat,el=run_attempts(v,jobs,rate=50)
    bc,cap,real=check_session(s)
    row=dict(v=v,sc='S4',ok=sum(1 for r in res if r[0]=='ok'),tally=tally(res),booked_count=bc,real_rows=real,retries=sum(r[1] for r in res),p50=round(pct(lat,50)),p95=round(pct(lat,95)),max=round(max(lat)),seconds=round(el,1))
    cleanup([s]); return row
import random
random.seed(7)
cur.execute("delete from booking where class_session_id in (select class_session_id from class_session where ends_at-starts_at=interval '5 minutes')"); cur.execute("delete from class_session where ends_at-starts_at=interval '5 minutes'")
reps=int(sys.argv[1]) if len(sys.argv)>1 else 5
for v in sys.argv[2].split(','):
    for sc in (S1,S2,S3):
        for _ in range(reps if v!='N' else 3):
            r=sc(v); print(json.dumps(r),flush=True)
    for _ in range(2): print(json.dumps(S4(v)),flush=True)
