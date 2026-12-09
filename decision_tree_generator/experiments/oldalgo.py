"""A numpy re-implementation of decision_tree_generator's tree builder (DecisionTreeGenerator.swift),
so the algorithm itself can be compared on arbitrary train/test splits.

Faithful points: one candidate threshold per feature (midpoint of the two class medians, median = sorted[n/2]);
rank = (positive fraction on a side) - (positive fraction at the node); a feature that separates the classes
outright ends the branch; grown until pure; leaves are +1 / -1; forest = k trees each missing one round-robin fold,
averaged with their accuracy as the weight.
Difference: where Swift calls fatalError (no feature improves either side) this emits a majority leaf.
"""
import sys
import numpy as np

sys.setrecursionlimit(100000)


def _median(a):
    n = a.shape[0]
    return np.partition(a, n // 2, axis=0)[n // 2]


def build(X, y, feats, idx=None, depth=0, max_depth=-1, counter=None):
    if idx is None:
        idx = np.arange(len(y))
    yi = y[idx]
    pos, neg = idx[yi == 1], idx[yi == 0]
    if counter is not None:
        counter[0] += 1
    if len(pos) == 0:
        return ("leaf", -1.0)
    if len(neg) == 0:
        return ("leaf", 1.0)
    Xp, Xn = X[pos][:, feats], X[neg][:, feats]
    orig = len(pos) / (len(pos) + len(neg))
    pmin, pmax, pmed = Xp.min(0), Xp.max(0), _median(Xp)
    nmin, nmax, nmed = Xn.min(0), Xn.max(0), _median(Xn)

    # features that separate the classes outright: a terminal node
    d1 = pmax < nmin
    d2 = nmax < pmin
    if d1.any() or d2.any():
        with np.errstate(divide="ignore", invalid="ignore"):
            r1 = np.where(d1, (nmin - pmax) / (nmed - pmed), -np.inf)
            r2 = np.where(d2, (pmin - nmax) / (pmed - nmed), -np.inf)
        r = np.maximum(r1, r2)
        k = int(np.argmax(r))            # ties -> lowest feature order
        if d1[k]:
            return ("if", feats[k], (pmax[k] + nmin[k]) / 2, ("leaf", 1.0), ("leaf", -1.0))
        return ("if", feats[k], (nmax[k] + pmin[k]) / 2, ("leaf", -1.0), ("leaf", 1.0))

    thr = (pmed + nmed) / 2
    lp = (Xp < thr).sum(0).astype(float)
    ln = (Xn < thr).sum(0).astype(float)
    gp, gn = len(pos) - lp, len(neg) - ln
    with np.errstate(divide="ignore", invalid="ignore"):
        ls = np.where(lp + ln > 0, lp / (lp + ln), 0.0)
        gs = np.where(gp + gn > 0, gp / (gp + gn), 0.0)
    rank = np.maximum(np.where(ls > orig, ls - orig, -np.inf), np.where(gs > orig, gs - orig, -np.inf))
    k = int(np.argmax(rank))
    if not np.isfinite(rank[k]):
        return ("leaf", 1.0 if len(pos) > len(neg) else -1.0)   # Swift: fatalError
    f, t = feats[k], thr[k]
    m = X[idx, f] < t
    return ("if", f, t,
            build(X, y, feats, idx[m], depth + 1, max_depth, counter),
            build(X, y, feats, idx[~m], depth + 1, max_depth, counter))


def evaluate(node, X):
    out = np.zeros(len(X))
    stack = [(node, np.arange(len(X)))]
    while stack:
        node, idx = stack.pop()
        if len(idx) == 0:
            continue
        if node[0] == "leaf":
            out[idx] = node[1]
            continue
        m = X[idx, node[1]] < node[2]
        stack.append((node[3], idx[m]))
        stack.append((node[4], idx[~m]))
    return out


def shape(node):
    leaves = dmax = 0
    stack = [(node, 1)]
    while stack:
        n, d = stack.pop()
        if n[0] == "leaf":
            leaves += 1
            dmax = max(dmax, d)
        else:
            stack.append((n[3], d + 1))
            stack.append((n[4], d + 1))
    return leaves, dmax


def forest(X, y, feats, k=8):
    """k trees, each trained without one round-robin fold (folds dealt separately per class, in file order)."""
    fold = np.zeros(len(y), dtype=int)
    for cls in (0, 1):
        ii = np.where(y == cls)[0]
        fold[ii] = np.arange(len(ii)) % k
    trees = []
    for i in range(k):
        tr = np.where(fold != i)[0]
        va = np.where(fold == i)[0]
        t = build(X, y, feats, tr)
        acc = ((evaluate(t, X[va]) >= 0) == (y[va] == 1)).mean()
        trees.append((t, acc))
    return trees


def forest_score(trees, X):
    return sum(evaluate(t, X) * w for t, w in trees) / len(trees)
