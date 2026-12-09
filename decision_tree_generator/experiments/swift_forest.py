"""Parse the generated Swift decision trees into node tuples and evaluate them with numpy."""
import re, os, sys
import numpy as np

TREES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "StarDecisionTrees", "Sources", "StarDecisionTrees")
FEATURES = ("size,width,height,centerX,centerY,minX,minY,maxX,maxY,hypotenuse,aspectRatio,fillAmount,surfaceAreaRatio,"
            "averagebrightness,medianBrightness,maxBrightness,numberOfNearbyOutliersInSameFrame,maxHoughTransformCount,"
            "pixelBorderAmount,averageLineVariance,medianLineVariance,lineLength,nearbyDirectOverlapScore,"
            "boundingBoxOverlapScore,lineIntensityScore,borderBrightness,bunchCount,medianBunchSize,maxBunchSize,"
            "neighborLineThetaScore,neighborLineRhoScore,neighborLineSizeScore,neighborLineBrightnessScore,"
            "neighborLineDistanceScore,linePixelScore").split(",")
FIDX = {n: i for i, n in enumerate(FEATURES)}

IF_RE = re.compile(r"^\s*if (?:await )?group\.decisionTreeValue(?:Async)?\(for: \.(\w+)\) < (\S+) \{$")
RET_RE = re.compile(r"^\s*return (-?[\d.eE+-]+|-?inf|nan)$")
SUB_RE = re.compile(r"^\s*return await (subtree_\w+)\(group\)$")
FUNC_RE = re.compile(r"^\s*fileprivate func (subtree_\w+)\(")
ROOT_RE = re.compile(r"public func classification\(of group: ClassifiableOutlierGroup\)")


def parse_tree(path):
    lines = open(path).read().split("\n")
    funcs, i, n = {}, 0, len(lines)

    def parse_node(i):
        while lines[i].strip() == "":
            i += 1
        m = IF_RE.match(lines[i])
        if m:
            less, i = parse_node(i + 1)
            while lines[i].strip() == "":
                i += 1
            assert lines[i].strip() == "} else {", (path, i, lines[i])
            greater, i = parse_node(i + 1)
            while lines[i].strip() == "":
                i += 1
            assert lines[i].strip() == "}", (path, i, lines[i])
            return ("if", FIDX[m.group(1)], float(m.group(2)), less, greater), i + 1
        m = RET_RE.match(lines[i])
        if m:
            return ("leaf", float(m.group(1))), i + 1
        m = SUB_RE.match(lines[i])
        if m:
            return ("ref", m.group(1)), i + 1
        raise ValueError((path, i, lines[i]))

    while i < n:
        if ROOT_RE.search(lines[i]):
            j = i + 1
            while lines[j].strip() != "{":
                j += 1
            funcs["root"], i = parse_node(j + 1)
            continue
        m = FUNC_RE.match(lines[i])
        if m:
            funcs[m.group(1)], i = parse_node(i + 1)
            continue
        i += 1
    return funcs


def stats(funcs):
    leaves = depth_max = 0
    used = set()
    stack = [(funcs["root"], 1)]
    while stack:
        node, d = stack.pop()
        if node[0] == "ref":
            node = funcs[node[1]]
        if node[0] == "leaf":
            leaves += 1
            depth_max = max(depth_max, d)
        else:
            used.add(node[1])
            stack.append((node[3], d + 1))
            stack.append((node[4], d + 1))
    return leaves, depth_max, used


def evaluate(funcs, X):
    out = np.zeros(len(X))
    stack = [(funcs["root"], np.arange(len(X)))]
    while stack:
        node, idx = stack.pop()
        if len(idx) == 0:
            continue
        if node[0] == "ref":
            node = funcs[node[1]]
        if node[0] == "leaf":
            out[idx] = node[1]
            continue
        m = X[idx, node[1]] < node[2]
        stack.append((node[3], idx[m]))
        stack.append((node[4], idx[~m]))
    return out


def load_forest(name):
    src = open(f"{TREES}/OutlierGroupForestClassifier_{name}.swift").read()
    members = re.findall(r"total \+= await self\.tree_(\w+)\.classification\(of: group\) \* ([\d.]+)", src)
    return [(parse_tree(f"{TREES}/OutlierGroupDecisionTreeForest_{t}.swift"), float(w)) for t, w in members]


def forest_score(forest, X):
    return sum(evaluate(f, X) * w for f, w in forest) / len(forest)


if __name__ == "__main__":
    for name in ("f9f52500", "2436760d"):
        forest = load_forest(name)
        print(name, [(stats(f)[0], stats(f)[1], len(stats(f)[2])) for f, _ in forest])
        used = set().union(*[stats(f)[2] for f, _ in forest])
        print("  features used:", len(used), "unused:", [FEATURES[i] for i in range(35) if i not in used])
