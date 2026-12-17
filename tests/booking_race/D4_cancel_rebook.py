# Cancel and rebook checks for ADR-2. Run on a test copy only. Usage: PF_DSN=... python3 D4_cancel_rebook.py
import sys, os
HERE=os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0,HERE)
# reuse the setup part of D4_run.py (helpers and member pools); the scenario runner at the end is skipped
exec(open(os.path.join(HERE,'D4_run.py')).read().split("import random\nrandom.seed(7)")[0])
import random
random.seed(3)
V=os.environ.get('PF_VARIANT','A')   # A: plain SQL as the owner; F: book_class() and cancel_booking() as a logged-in member
def cancel(c,sess,member,ms,is_pack):
    cu=c.cursor(); cu.execute("set search_path=pulsefit")
    if V=='F':
        try:
            cu.execute("select set_config('request.jwt.claims', json_build_object('sub', auth_user_id)::text, true) from member where member_id=%s",(member,))
            cu.execute("set local role authenticated")
            cu.execute("select booking_id from booking where class_session_id=%s and member_id=%s",(sess,member)); bid=cu.fetchone()[0]   # a member sees their own booking
            cu.execute("select cancel_booking(%s)",(bid,)); c.commit(); return True
        except psycopg2.Error: c.rollback(); return False
    cu.execute("update class_session set booked_count=booked_count-1 where class_session_id=%s and starts_at>now()",(sess,))
    if cu.rowcount==0: c.rollback(); return False
    if is_pack: cu.execute("update membership set classes_left=classes_left+1 where membership_id=%s",(ms,))
    cu.execute("update booking set status='cancelled',cancelled_at=now() where class_session_id=%s and member_id=%s and status='booked'",(sess,member))
    if cu.rowcount==0: c.rollback(); return False
    c.commit(); return True
cur.execute("delete from booking where class_session_id in (select class_session_id from class_session where ends_at-starts_at=interval '5 minutes')"); cur.execute("delete from class_session where ends_at-starts_at=interval '5 minutes'")
c=pool[0]
# T1: one pack member books, cancels, then 10 simultaneous rebook attempts
m=random.choice(PCK); runno[0]=0; s=new_session(30); snap=snapshot([m[1]]); cur.execute("update membership set classes_left=3 where membership_id=%s",(m[1],))
print("book:",book(c,V,s,m[0],m[1],True)); print("cancel:",cancel(c,s,m[0],m[1],True))
cur.execute("select classes_left from membership where membership_id=%s",(m[1],)); print("after cancel classes_left",cur.fetchone()[0],"(expect 3)")
res,lat,el=run_attempts(V,[(s,m[0],m[1],True)]*10)
cur.execute("select classes_left from membership where membership_id=%s",(m[1],)); left=cur.fetchone()[0]
print("T1 rebook x10:",tally(res),"classes_left",left,"(expect 2)","session",check_session(s))
restore(snap); cleanup([s])
# T2: full class (30), one member cancels, then that member + 5 others try at once
runno[0]=1; s=new_session(30); mem=random.sample(UNL,36)
for x in mem[:30]: assert book(c,V,s,x[0],x[1],False)[0]=='ok'
print("full:",check_session(s), book(c,V,s,mem[30][0],mem[30][1],False))
cancel(c,s,mem[0][0],mem[0][1],False)
jobs=[(s,mem[0][0],mem[0][1],False)]+[(s,x[0],x[1],False) for x in mem[30:35]]
oks=[]
for rep in range(1):
    res,lat,el=run_attempts(V,jobs)
print("T2 1 free place, 6 attempts:",tally(res),"session",check_session(s))
cleanup([s])
# T3: 20 rounds: cancel and new booking racing on a full class
bad=0
for i in range(20):
    runno[0]=2; s=new_session(30); mem=random.sample(UNL,40)
    for x in mem[:30]: book(c,V,s,x[0],x[1],False)
    jobs=[(s,x[0],x[1],False) for x in mem[30:40]]
    ths=[]; out={}
    def cancel_job():
        out['c']=cancel(pool[100],s,mem[0][0],mem[0][1],False)
    t=threading.Thread(target=cancel_job); t.start()
    res,lat,el=run_attempts(V,jobs); t.join()
    bc,cap,real=check_session(s)
    ok=sum(1 for r in res if r[0]=='ok')
    if not (bc==real and bc<=cap and ok<=1): bad+=1; print("BAD",bc,real,cap,ok,out)
    cleanup([s])
print("T3 cancel racing 10 bookings on full class, 20 rounds, bad rounds:",bad)
cur.execute("select count(*) from class_session where booked_count<>(select count(*) from booking b where b.class_session_id=class_session.class_session_id and b.status in ('booked','attended','no_show'))"); print("counter mismatches:",cur.fetchone()[0])
