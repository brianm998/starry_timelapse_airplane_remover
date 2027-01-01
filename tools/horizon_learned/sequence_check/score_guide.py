"""Check 3's one scoring, against the limits written in the plan beforehand."""
import score,numpy as np
S=[('03_01_2025-a9-1','p0-03_01_2025-a9-1'),('05_16_2026-a9-3','p0-05_16_2026-a9-3'),('10_17-video','p0-10_17_2026-a9-1')]
G=['guide11','guide12','guide13']; N=['net11','net12','net13']
R={}
for seq,sid in S:
    s=score.samples[sid]; base=score.common.ROOT/s['path']; M={score.common.stem(x.get('applies_to') or x['file']):base/x['file'] for x in s['masks']}
    P=[(f['index'],*score.painted(M[score.common.stem(f['file'])])) for f in s['frames'] if score.common.stem(f['file']) in M]
    for k in ['star']+N+G:
        for st in('','.combined'):
            r=np.memmap(f'{score.C}{seq}.{k}{st}.rows','<i4','r').reshape(-1,6000)
            v=np.array([score.score(r[i],t,h) for i,t,h in P]); off=np.median([np.where(r[i]<0,h,r[i])-t for i,t,h in P])
            R[seq,k,st]=(v.mean(0),v[:,0],off)
m=lambda ks,st:np.array([[R[q,k,st][0] for q,_ in S] for k in ks])
for st in('','.combined'):
    for n,ks in(('star',['star']),('network',N),('guided',G)):
        x=m(ks,st); print(f"{n:8}{st or ' raw':10} shoots {x.mean(0).round(3).tolist()} average {x.mean((0,1)).round(3)} each run {x.mean(1)[:,0].round(3)}  10_17 each run {x[:,2,0].round(3)}  offset px {[round(float(np.mean([R[q,k,st][2] for k in ks])),1) for q,_ in S]}")
print('\nper frame, combined: star / network / guided')
for q,_ in S:
    for n,ks in(('star',['star']),('network',N),('guided',G)): print(q[:5],f'{n:8}',np.mean([R[q,k,'.combined'][1] for k in ks],0).round(2))
g,s=m(G,'.combined'),m(['star'],'.combined')[0]; a=g.mean((0,1)); w=g.mean(0)[:,0]/s[:,0]
c=[a[0]<=.19,a[1]<=.91,(w<=2).all(),(g.mean(1)[:,0]<s.mean(0)[0]).all()]
print('\n1 average <= 0.19:',a[0].round(4),c[0],'\n2 p95 <= 0.91:',a[1].round(4),c[1],'\n3 worst ratio <= 2:',w.round(2),c[2],'\n4 every run below star',s.mean(0)[0].round(4),':',g.mean(1)[:,0].round(4),c[3],'\nRESULT','GO' if all(c) else 'NO GO')
