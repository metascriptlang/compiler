# The arms of bench.ms written as a Nim author would, in the same order with the same sizes. A cyclic type is a plain
# ref under --mm:orc; the Owned/Unowned arm is a ref with a {.cursor.} parent edge. Build with -d:nimAllocStats to
# print the allocator's counts on stderr at exit.

import std/[algorithm, os]

when defined(nimAllocStats):
  import std/importutils
  privateAccess(AllocStats)

let smoke = paramCount() >= 2 and paramStr(2) == "smoke"

type Node = ref object
  left, right: Node

proc make(depth: int32): Node =
  if depth == 0:
    return Node()
  Node(left: make(depth - 1), right: make(depth - 1))

proc count(node: Node): int64 =
  if node.left.isNil or node.right.isNil:
    return 1
  1 + count(node.left) + count(node.right)

proc binaryTrees(): int64 =
  const minDepth = 4'i32
  let maxDepth = if smoke: 10'i32 else: 18'i32
  var total: int64 = count(make(maxDepth + 1))
  let longLived = make(maxDepth)
  var depth = minDepth
  while depth <= maxDepth:
    let iterations = 1'i32 shl (maxDepth - depth + minDepth)
    for i in 0'i32 ..< iterations:
      total += count(make(depth))
    depth += 2
  total + count(longLived)

type Link = ref object
  value: int32
  next, prev: Link

proc buildAndWalk(round, length: int32): int64 =
  let offset = round mod 7
  let head = Link(value: offset)
  var tail = head
  for i in 1'i32 ..< length:
    let link = Link(value: i + offset)
    tail.next = link
    link.prev = tail
    tail = link
  var sum: int64 = 0
  var forward = head
  while not forward.isNil:
    sum += forward.value
    forward = forward.next
  var backward = tail
  while not backward.isNil:
    sum += backward.value
    backward = backward.prev
  sum

proc cyclicList(): int64 =
  var total: int64 = 0
  let rounds = if smoke: 100'i32 else: 10000'i32
  for round in 0'i32 ..< rounds:
    total += buildAndWalk(round, 1000)
  total

proc stringChurn(): int64 =
  var matches: int64 = 0
  var totalLength: int64 = 0
  let rounds = if smoke: 40000'i32 else: 4000000'i32
  for i in 0'i32 ..< rounds:
    let a = "key" & $(i mod 100000)
    let b = a & ":" & $(i mod 977)
    let c = b[3 .. 5]
    let target = $(i mod 1000)
    totalLength += b.len
    if c == target:
      matches += 1
  matches * 1000003 + totalLength

import std/tables

proc mapChurn(): int64 =
  var table = initTable[string, int32]()
  var state: int64 = 1
  var sum: int64 = 0
  let rounds = if smoke: 40000'i32 else: 4000000'i32
  for i in 0'i32 ..< rounds:
    state = (state * 1103515245 + 12345) and 0x7fffffff
    let key = "k" & $((state shr 8) mod 100000)
    let op = i mod 3
    if op == 0:
      table[key] = i
    elif op == 1:
      if key in table:
        sum += table[key]
    else:
      table.del(key)
  sum * 1000003 + int64(table.len)

type Item = object
  key: int32
  name: string

proc nextRandom(state: int64): int64 =
  (state * 1103515245 + 12345) and 0x7fffffff

proc structVecRound(seed: int64): int64 =
  let count = if smoke: 3000'i32 else: 300000'i32
  var state = seed
  var items: seq[Item] = @[]
  for i in 0'i32 ..< count:
    state = nextRandom(state)
    let key = int32(state shr 8)
    items.add(Item(key: key, name: "n" & $key))
  for i in 0'i32 ..< count div 2:
    let j = count - 1 - i
    swap(items[i], items[j])
  items.sort(proc(a, b: Item): int = int(a.key) - int(b.key))
  var moved: seq[Item] = @[]
  while items.len > 0:
    moved.add(items.pop())
  var sum: int64 = 0
  for j in 0 ..< moved.len:
    sum += int64(moved[j].key) * int64((j mod 13) + 1) + int64(moved[j].name.len)
  sum

proc structVec(): int64 =
  var total: int64 = 0
  for r in 0'i32 ..< 6'i32:
    total += structVecRound(int64(r + 1))
  total

type Box = ref object
  total: int64

proc closuresRound(count: int32): int64 =
  let box = Box()
  var calls: seq[proc(): int64 {.closure.}] = @[]
  for i in 0'i32 ..< count:
    closureScope:
      var c: int64 = i
      calls.add(proc(): int64 =
        c += 1
        box.total += c mod 3
        c)
  var sum: int64 = 0
  for pass in 0 ..< 3:
    for i in 0 ..< calls.len:
      sum += calls[i]()
  sum + box.total

proc closures(): int64 =
  var total: int64 = 0
  let rounds = if smoke: 2 else: 100
  for r in 0 ..< rounds:
    total += closuresRound(if smoke: 5000'i32 else: 500000'i32)
  total

type TNode = ref object
  id: int32
  parent: TNode
  kids: seq[TNode]

proc growTree(depth: int32, p: TNode) =
  if depth == 0: return
  for i in 0 ..< 4:
    let n = TNode(id: depth)
    n.parent = p
    p.kids.add n
    growTree(depth - 1, n)

proc growHandOver(depth: int32, p: TNode) =
  if depth == 0: return
  for i in 0 ..< 4:
    let n = TNode(id: depth)
    n.parent = p
    growHandOver(depth - 1, n)
    p.kids.add n

proc sumTree(n: TNode): int64 =
  result = n.id
  if not n.parent.isNil: result += n.parent.id
  for i in 0 ..< n.kids.len: result += sumTree(n.kids[i])

proc treeBack(): int64 =
  var total: int64 = 0
  let rounds = if smoke: 1'i32 else: 30'i32
  for r in 0'i32 ..< rounds:
    let root = TNode()
    growTree(if smoke: 6'i32 else: 9'i32, root)
    total += sumTree(root)
  total

proc treeHandOver(): int64 =
  var total: int64 = 0
  let rounds = if smoke: 1'i32 else: 30'i32
  for r in 0'i32 ..< rounds:
    let root = TNode()
    growHandOver(if smoke: 6'i32 else: 9'i32, root)
    total += sumTree(root)
  total

type ONode = ref object
  id: int32
  parent {.cursor.}: ONode
  kids: seq[ONode]

proc growOwned(depth: int32, p: ONode) =
  if depth == 0: return
  for i in 0 ..< 4:
    let n = ONode(id: depth)
    n.parent = p
    p.kids.add n
    growOwned(depth - 1, n)

proc sumOwned(n: ONode): int64 =
  result = n.id
  if not n.parent.isNil: result += n.parent.id
  for i in 0 ..< n.kids.len: result += sumOwned(n.kids[i])

proc treeBackOwned(): int64 =
  var total: int64 = 0
  let rounds = if smoke: 1'i32 else: 30'i32
  for r in 0'i32 ..< rounds:
    let root = ONode()
    growOwned(if smoke: 6'i32 else: 9'i32, root)
    total += sumOwned(root)
  total

proc windowSum(view: openArray[int32], xs: var seq[int32]): int64 =
  var s: int64 = 0
  for i in 0 ..< view.len: s += view[i]
  if (s and 0xfff) == 0: xs.add 1
  s

proc viewSlice(): int64 =
  var xs: seq[int32] = @[]
  for i in 0'i32 ..< 1024'i32: xs.add i
  var total: int64 = 0
  let calls = if smoke: 20000'i32 else: 20000000'i32
  for k in 0'i32 ..< calls:
    let at = (k * 7) mod (int32(xs.len) - 64)
    total += windowSum(xs.toOpenArray(int(at), int(at) + 63), xs)
  total + int64(xs.len)

proc viewWhole(): int64 =
  var xs: seq[int32] = @[]
  for i in 0'i32 ..< 1024'i32: xs.add i
  var total: int64 = 0
  let calls = if smoke: 20000'i32 else: 20000000'i32
  for k in 0'i32 ..< calls:
    xs[k mod 1024] = k and 0xff
    total += windowSum(xs.toOpenArray(0, xs.high), xs)
  total + int64(xs.len)

type HNode = ref object
  id: int32
  parent, left, right: HNode

proc buildHeap(depth: int32, p: HNode): HNode =
  let n = HNode(id: depth)
  n.parent = p
  if depth > 0:
    n.left = buildHeap(depth - 1, n)
    n.right = buildHeap(depth - 1, n)
  n

proc sumHeap(n: HNode): int64 =
  result = n.id
  if not n.parent.isNil: result += n.parent.id
  if not n.left.isNil: result += sumHeap(n.left)
  if not n.right.isNil: result += sumHeap(n.right)

proc bigHeap(): int64 =
  let root = buildHeap(if smoke: 12'i32 else: 22'i32, nil)
  var total: int64 = 0
  let rounds = if smoke: 100'i32 else: 20000'i32
  for round in 0'i32 ..< rounds:
    total += buildAndWalk(round, 100)
  total + sumHeap(root)

let arm = if paramCount() >= 1: paramStr(1) else: ""
var checksum: int64 = 0
case arm
of "binaryTrees": checksum = binaryTrees()
of "cyclicList": checksum = cyclicList()
of "stringChurn": checksum = stringChurn()
of "mapChurn": checksum = mapChurn()
of "structVec": checksum = structVec()
of "closures": checksum = closures()
of "treeBack": checksum = treeBack()
of "treeBackOwned": checksum = treeBackOwned()
of "treeHandOver": checksum = treeHandOver()
of "viewSlice": checksum = viewSlice()
of "viewWhole": checksum = viewWhole()
of "bigHeap": checksum = bigHeap()
else:
  stderr.writeLine "bench: unknown arm '" & arm & "'"
  quit(2)
echo arm, " ", checksum
when defined(nimAllocStats):
  let stats = getAllocStats()
  stderr.writeLine "nimAlloc\tallocs\t", stats.allocCount, "\tfrees\t", stats.deallocCount
