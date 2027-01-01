"""How far each line sits above (-) or below (+) the painted one, and its error over the middle 80% of the width."""
import score,numpy as np
for seq,sid in(('03_01_2025-a9-1','p0-03_01_2025-a9-1'),('05_16_2026-a9-3','p0-05_16_2026-a9-3'),('10_17-video','p0-10_17_2026-a9-1')):
    s=score.samples[sid]; base=score.common.ROOT/s['path']; M={score.common.stem(x.get('applies_to') or x['file']):base/x['file'] for x in s['masks']}
    P=[(f['index'],score.painted(M[score.common.stem(f['file'])])[0]) for f in s['frames'] if score.common.stem(f['file']) in M]
    for st in('','.combined'):
        for k in score.KINDS:
            R=np.memmap(f'{score.C}{seq}.{k}{st}.rows','<i4','r').reshape(-1,6000); e=np.array([np.where(R[i]<0,4000,R[i])-t for i,t in P],float); m=e[:,600:5400]
            print(f'{seq[:10]} {st[1:] or "raw":8} {k:5} median signed {np.median(e):5.1f}px  mean |e| {np.abs(e).mean()/40:.3f}%  middle 80% {np.abs(m).mean()/40:.3f}%  within 12px {np.mean(np.abs(e)<=12)*100:.0f}%')
