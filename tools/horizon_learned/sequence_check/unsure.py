"""Would falling back to star where the network is unsure help? Check 1's lines, by how unsure the network was."""
import score,numpy as np
C=score.C; S=[('03_01_2025-a9-1','p0-03_01_2025-a9-1'),('05_16_2026-a9-3','p0-05_16_2026-a9-3'),('10_17-video','p0-10_17_2026-a9-1')]
T=[]
for seq,sid in S:
    s=score.samples[sid]; base=score.common.ROOT/s['path']; M={score.common.stem(x.get('applies_to') or x['file']):base/x['file'] for x in s['masks']}
    R={(k,st):np.memmap(f'{C}{seq}.{k}{st}.rows','<i4','r').reshape(-1,6000) for k in score.KINDS for st in('','.combined')}
    for k in score.KINDS[1:]:
        u=np.load(f'{C}{seq}.{k}.unsure.npy'); print(seq,k,'unsure percentiles 5/50/95 over all frames',np.percentile(u,[5,50,95]).round(2))
        for f in s['frames']:
            if score.common.stem(f['file']) not in M: continue
            i=f['index']; t,h=score.painted(M[score.common.stem(f['file'])]); g=lambda K,st:score.score(R[K,st][i],t,h)[0]
            T.append((seq,k,i,u[i],g('star',''),g(k,''),g('star','.combined'),g(k,'.combined')))
print('\nmean of 3 runs: frame, unsure, star raw, net raw, star combined, net combined')
for seq,_ in S:
    for i in sorted({t[2] for t in T if t[0]==seq}):
        v=np.array([t[3:] for t in T if t[0]==seq and t[2]==i]).mean(0); print(seq[:5],i,v.round(2))
a=np.array([t[3:] for t in T]); q=np.array([t[0] for t in T]); r=np.argsort(np.argsort(a[:,0])); e=np.argsort(np.argsort(a[:,2])); print('rank corr unsure vs net raw error',np.corrcoef(r,e)[0,1].round(2))
print('limit: frames the network calls sure (kept) vs unsure; star/net combined')
for L in np.quantile(a[:,0],[.25,.5,.75,.9]):
    for n,m in(('sure',a[:,0]<=L),('unsure',a[:,0]>L)): print(f'{L:.2f} {n:6} n={m.sum():2} raw {a[m,1].mean():.2f}/{a[m,2].mean():.2f} combined {a[m,3].mean():.2f}/{a[m,4].mean():.2f}', {s[:5]:int((m&(q==s)).sum()) for s,_ in S})
d=[('star',[ 'star']),('net',score.KINDS[1:])]
for st in('','.combined'):
    for n,ks in d:
        per=[]
        for seq,sid in S:
            s=score.samples[sid]; base=score.common.ROOT/s['path']; M={score.common.stem(x.get('applies_to') or x['file']):base/x['file'] for x in s['masks']}
            per.append(np.mean([score.score(np.memmap(f'{C}{seq}.{k}{st}.rows','<i4','r').reshape(-1,6000)[f['index']],*score.painted(M[score.common.stem(f['file'])])) for k in ks for f in s['frames'] if score.common.stem(f['file']) in M],0))
        print(n,st or 'raw','per shoot',np.round(per,3).tolist(),'average',np.mean(per,0).round(3))
