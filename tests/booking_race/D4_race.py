import psycopg2, threading, time, random, statistics, sys, json, os
from psycopg2 import errors
DSN=os.environ.get("PF_DSN","dbname=pf")   # e.g. "postgresql://user:pass@host:5432/postgres"
NCONN=110
def conn():
    c=psycopg2.connect(DSN); c.autocommit=False; return c
admin=conn(); admin.autocommit=True
cur=admin.cursor()
cur.execute("set search_path=pulsefit")
# variant F needs a login for each member: give every member without one a made-up auth_user_id (test copy only)
cur.execute("update member set auth_user_id=md5('pf-member-'||member_id)::uuid where auth_user_id is null")
cur.execute("select (current_date+1)")
TOM=cur.fetchone()[0]
pool=[conn() for _ in range(NCONN)]
pool_q=list(range(NCONN)); lock=threading.Lock()

COUNTED=('booked','attended','no_show')
PF_CODES={'PF001':'full','PF002':'noclasses','PF003':'dup'}
class Full(Exception): pass
class NoClasses(Exception): pass
class Dup(Exception): pass

def book(c, variant, sess, member, ms, is_pack):
    """one booking attempt; returns ('ok'|'full'|'noclasses'|'dup'|'error:<code>', retries)"""
    retries=0
    while True:
        try:
            cu=c.cursor()
            cu.execute("set search_path=pulsefit")
            if variant=='C':
                cu.execute("set transaction isolation level serializable")
            if variant=='F':
                # the real path with row level security: a logged-in member calls book_class() once
                cu.execute("select set_config('request.jwt.claims', json_build_object('sub', auth_user_id)::text, true) from member where member_id=%s",(member,))
                cu.execute("set local role authenticated")
                cu.execute("select pulsefit.book_class(%s,%s)",(sess,ms))
                c.commit(); return 'ok',retries
            if variant=='A':
                cu.execute("update class_session set booked_count=booked_count+1 where class_session_id=%s and booked_count<capacity and starts_at>now()",(sess,))
                if cu.rowcount==0: raise Full()
                if is_pack:
                    cu.execute("update membership set classes_left=classes_left-1 where membership_id=%s and classes_left>0 and starts_on<=%s and ends_on>=%s",(ms,TOM,TOM))
                    if cu.rowcount==0: raise NoClasses()
            elif variant=='B':
                cu.execute("select booked_count<capacity from class_session where class_session_id=%s for update",(sess,))
                if not cu.fetchone()[0]: raise Full()
                if is_pack:
                    cu.execute("select classes_left from membership where membership_id=%s for update",(ms,))
                    if cu.fetchone()[0]<=0: raise NoClasses()
                    cu.execute("update membership set classes_left=classes_left-1 where membership_id=%s",(ms,))
                cu.execute("update class_session set booked_count=booked_count+1 where class_session_id=%s",(sess,))
            elif variant=='C':
                cu.execute("select count(*), max(capacity) from booking b join class_session s using(class_session_id) where class_session_id=%s and b.status in %s group by s.capacity",(sess,COUNTED))
                r=cu.fetchone()
                if r is None:
                    cu.execute("select capacity from class_session where class_session_id=%s",(sess,)); r=(0,cu.fetchone()[0])
                if r[0]>=r[1]: raise Full()
                if is_pack:
                    cu.execute("select classes_left from membership where membership_id=%s",(ms,))
                    if cu.fetchone()[0]<=0: raise NoClasses()
                    cu.execute("update membership set classes_left=classes_left-1 where membership_id=%s",(ms,))
                cu.execute("update class_session set booked_count=booked_count+1 where class_session_id=%s",(sess,))
            elif variant=='N':   # naive: read, decide in Python, write back
                cu.execute("select booked_count,capacity from class_session where class_session_id=%s",(sess,))
                bc,cap=cu.fetchone()
                if bc>=cap: raise Full()
                if is_pack:
                    cu.execute("select classes_left from membership where membership_id=%s",(ms,))
                    cl=cu.fetchone()[0]
                    if cl<=0: raise NoClasses()
                    time.sleep(0.002)
                    cu.execute("update membership set classes_left=%s where membership_id=%s",(cl-1,ms))
                time.sleep(0.002)
                cu.execute("update class_session set booked_count=%s where class_session_id=%s",(bc+1,sess))
            # booking row (rebook after cancel reuses the row)
            cu.execute("""insert into booking(class_session_id,member_id,membership_id,status) values(%s,%s,%s,'booked')
                          on conflict (class_session_id,member_id) do update set status='booked',cancelled_at=null,booked_at=now(),membership_id=excluded.membership_id
                          where booking.status='cancelled'""",(sess,member,ms))
            if cu.rowcount==0: raise Dup()
            c.commit(); return 'ok',retries
        except Full: c.rollback(); return 'full',retries
        except NoClasses: c.rollback(); return 'noclasses',retries
        except Dup: c.rollback(); return 'dup',retries
        except (errors.SerializationFailure, errors.DeadlockDetected) as e:
            c.rollback(); retries+=1
            if retries>30: return 'error:retries',retries
            time.sleep(random.uniform(0.001,0.01)*retries)
        except psycopg2.Error as e:
            c.rollback()
            if e.pgcode in PF_CODES: return PF_CODES[e.pgcode],retries   # errors raised by book_class()
            return 'error:'+(e.pgcode or '?'),retries

def run_attempts(variant, jobs, rate=None):
    """jobs: list of (sess,member,ms,is_pack). rate: attempts/second (None = all at once)."""
    res=[None]*len(jobs); lat=[None]*len(jobs)
    barrier=threading.Barrier(len(jobs)) if rate is None else None
    free=list(range(NCONN)); fl=threading.Lock(); sem=threading.Semaphore(NCONN)
    def worker(i):
        sem.acquire()
        with fl: ci=free.pop()
        try:
            if barrier: barrier.wait()
            t=time.perf_counter()
            r=book(pool[ci],variant,*jobs[i])
            lat[i]=(time.perf_counter()-t)*1000; res[i]=r
        finally:
            with fl: free.append(ci)
            sem.release()
    ths=[]
    t0=time.perf_counter()
    for i in range(len(jobs)):
        th=threading.Thread(target=worker,args=(i,)); th.start(); ths.append(th)
        if rate: time.sleep(1.0/rate)
    for th in ths: th.join()
    return res,lat,time.perf_counter()-t0

def pct(xs,p):
    xs=sorted(xs); return xs[min(len(xs)-1,int(round(p/100*(len(xs)-1))))]
