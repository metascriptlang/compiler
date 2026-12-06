-- Lua twin of bench.ms for LuaJIT -joff, LuaJIT -jon and Lua 5.4: same rows, same rounds, same columns.
-- os.clock is process CPU time; Lua has no portable wall clock.

local MIN_ROUND_MS, ROUNDS = 250.0, 3
local clock = os.clock

local function round(op)
	local calls = 1
	while true do
		local start = clock()
		for _ = 1, calls do op() end
		local elapsed = (clock() - start) * 1000.0
		if elapsed >= MIN_ROUND_MS then return elapsed / calls end
		calls = elapsed < 1.0 and calls * 16 or math.ceil(calls * (MIN_ROUND_MS * 1.2 / elapsed))
	end
end

local function fixed(value, digits)
	local scale = 10 ^ digits
	return string.format("%.15g", math.floor(value * scale + 0.5) / scale)
end

local function bench(name, perCallBytes, op)
	local rates = {}
	for r = 1, ROUNDS do
		local ms = round(op)
		rates[r] = perCallBytes > 0 and perCallBytes / ms / 1000.0 or ms * 1000.0
	end
	table.sort(rates)
	local median = rates[2]
	local spread = (rates[3] - rates[1]) / median * 100.0
	local unit = perCallBytes > 0 and "MB/s" or "us/op"
	print(string.format("%-28s%-18s%s", name, fixed(median, 3) .. " " .. unit, "spread " .. fixed(spread, 1) .. "%"))
end

local sink = 0

local counted = { count = nil }

local function area(s)
	local k = s.kind
	if k == "circle" then return s.r * s.r * 3.0 elseif k == "rect" then return s.w * s.h end
end

local function nArea(s)
	local k = s.kind
	if k == 0 then return s.r * s.r * 3.0 elseif k == 1 then return s.w * s.h end
end

local function tArea(s)
	if s.kind == 0 then return s.r * s.r * 3.0 end
	return s.w * s.h
end

local shapes, nShapes, tagged = {}, {}, {}
for i = 0, 999 do
	if i % 3 == 0 then
		shapes[i + 1] = { kind = "circle", r = i }
		nShapes[i + 1] = { kind = 0, r = i }
		tagged[i + 1] = { kind = 0, r = i, w = 0, h = 0 }
	else
		shapes[i + 1] = { kind = "rect", w = i, h = 2 }
		nShapes[i + 1] = { kind = 1, w = i, h = 2 }
		tagged[i + 1] = { kind = 1, r = 0, w = i, h = 2 }
	end
end

local function fib(n)
	if n < 2 then return n end
	return fib(n - 1) + fib(n - 2)
end

local function inc(x)
	return x + 1
end

local function makeScale(k)
	return function(x) return x * k end
end

local scale = makeScale(3)
local point = { x = 0, y = 0 }
local origin = { x = 1, y = 2 }
local holder = { p = point }
local pairHolder = { p = { x = 0, y = 0 } }
local counter = 1
local sqrt = math.sqrt

local ints = {}
for i = 0, 999 do ints[i + 1] = i end

local tbl = {}
for i = 0, 999 do tbl[i * 7919] = i end

bench("int add loop 1k", 0, function()
	local s = 0
	for i = 0, 999 do s = s + i end
	sink = sink + s
end)
bench("float add loop 1k", 0, function()
	local acc = 0.0
	for _ = 0, 999 do acc = acc + 1.5 end
	sink = sink + acc
end)
bench("int to float 1k", 0, function()
	local acc = 0.0
	for i = 0, 999 do acc = acc + i end
	sink = sink + acc
end)
bench("fib(25) recursion", 0, function() sink = sink + fib(25) end)
bench("module variable read 1k", 0, function()
	local s = 0
	for _ = 0, 999 do s = s + counter end
	sink = sink + s
end)
bench("module object read 1k", 0, function()
	local s = 0
	for _ = 0, 999 do s = s + origin.x end
	sink = sink + s
end)
bench("field read/write 1k", 0, function()
	local p = point
	p.x = 0
	p.y = 0
	for _ = 0, 999 do
		p.x = p.x + p.y
		p.y = p.y + 1
	end
	sink = sink + p.x
end)
bench("field ref store 1k", 0, function()
	local h, a, b = holder, point, origin
	for i = 0, 999 do
		if i % 2 == 0 then h.p = a else h.p = b end
	end
	sink = sink + h.p.x
end)
bench("ms call 1k", 0, function()
	local s = 0
	for i = 0, 999 do s = s + inc(i) end
	sink = sink + s
end)
bench("closure call 1k", 0, function()
	local f = scale
	local s = 0
	for i = 0, 999 do s = s + f(i) end
	sink = sink + s
end)
bench("Math.sqrt host call 1k", 0, function()
	local acc = 0.0
	for _ = 0, 999 do acc = sqrt(acc + 2.0) end
	sink = sink + acc
end)
if jit then
	local ffi = require("ffi")
	ffi.cdef("double sqrt(double x);")
	local csqrt = ffi.C.sqrt
	bench("user C sqrt call 1k", 0, function()
		local acc = 0.0
		for _ = 0, 999 do acc = csqrt(acc + 2.0) end
		sink = sink + acc
	end)
end
bench("array push 1k", 0, function()
	local out = {}
	for i = 0, 999 do out[i + 1] = i end
	sink = sink + #out
end)
bench("array index 1k", 0, function()
	local a = ints
	local s = 0
	for i = 1, 1000 do s = s + a[i] end
	sink = sink + s
end)
bench("string concat 1k", 0, function()
	local out = ""
	for _ = 0, 999 do out = out .. "ab" end
	sink = sink + #out
end)
bench("Map set 1k", 0, function()
	local m = tbl
	for i = 0, 999 do m[i * 7919] = i end
end)
bench("Map get 1k", 0, function()
	local m = tbl
	local s = 0
	for i = 0, 999 do
		local v = m[i * 7919]
		if v ~= nil then s = s + v end
	end
	sink = sink + s
end)
bench("object alloc 1k", 0, function()
	local s = 0
	for i = 0, 999 do
		local p = { x = i, y = i }
		s = s + p.x
	end
	sink = sink + s
end)

bench("union string tag 1k", 0, function()
	local xs, a = shapes, 0.0
	for i = 1, #xs do a = a + area(xs[i]) end
	sink = sink + a
end)

bench("union number tag 1k", 0, function()
	local xs, a = nShapes, 0.0
	for i = 1, #xs do a = a + nArea(xs[i]) end
	sink = sink + a
end)

bench("int tag record 1k", 0, function()
	local xs, a = tagged, 0.0
	for i = 1, #xs do a = a + tArea(xs[i]) end
	sink = sink + a
end)

bench("nullable local 1k", 0, function()
	local s, m = 0, nil
	for i = 0, 999 do
		if i % 2 == 0 then m = i else m = nil end
		if m ~= nil then s = s + m end
	end
	sink = sink + s
end)

bench("nullable field 1k", 0, function()
	local o, s = counted, 0
	for i = 0, 999 do
		if o.count ~= nil then s = s + o.count end
		if i % 2 == 0 then o.count = i else o.count = nil end
	end
	sink = sink + s
end)

local function pick(i) if i % 2 == 0 then return i end return nil end
bench("nullable returned 1k", 0, function()
	local s = 0
	for i = 0, 999 do
		local m = pick(i)
		if m ~= nil then s = s + m end
	end
	sink = sink + s
end)

local function makePair(i) return { a = i, b = i + 1 } end
bench("scalar struct returned 1k", 0, function()
	local s = 0
	for i = 0, 999 do
		local p = makePair(i)
		s = s + p.a + p.b
	end
	sink = sink + s
end)

bench("nullable string local 1k", 0, function()
	local s, m = 0, nil
	for i = 0, 999 do
		if i % 2 == 0 then m = "ab" else m = nil end
		if m ~= nil then s = s + #m end
	end
	sink = sink + s
end)

local taggedNames = { "ab", "cd" }
bench("struct with string local 1k", 0, function()
	local s = 0
	local t = { name = taggedNames[1], n = 0 }
	for i = 0, 999 do
		t = { name = taggedNames[i % 2 + 1], n = i }
		s = s + #t.name + t.n
	end
	sink = sink + s
end)

local function weighNamed(t) return #t.name + t.n end
bench("struct with string passed 1k", 0, function()
	local s = 0
	for i = 0, 999 do
		local t = { name = taggedNames[i % 2 + 1], n = i }
		s = s + weighNamed(t)
	end
	sink = sink + s
end)

local function makeNamed(i) return { name = taggedNames[i % 2 + 1], n = i } end
bench("struct with string returned 1k", 0, function()
	local s = 0
	for i = 0, 999 do
		local t = makeNamed(i)
		s = s + #t.name + t.n
	end
	sink = sink + s
end)

local VShape = {}
VShape.__index = VShape
function VShape.area(self) return 0.0 end
local VCircle = setmetatable({}, { __index = VShape })
VCircle.__index = VCircle
function VCircle.new(r) return setmetatable({ r = r }, VCircle) end
function VCircle.area(self) return self.r * self.r * 3.0 end
local VRect = setmetatable({}, { __index = VShape })
VRect.__index = VRect
function VRect.new(w, h) return setmetatable({ w = w, h = h }, VRect) end
function VRect.area(self) return self.w * self.h end
local VSq = setmetatable({}, { __index = VRect })
VSq.__index = VSq
function VSq.new(s) return setmetatable({ w = s, h = s }, VSq) end
function VSq.area(self) return self.w * self.w end
local vShapes = {}
for i = 0, 999 do
	local k = i % 3
	if k == 0 then vShapes[#vShapes + 1] = VCircle.new(1.0)
	elseif k == 1 then vShapes[#vShapes + 1] = VRect.new(2.0, 3.0)
	else vShapes[#vShapes + 1] = VSq.new(2.0) end
end
bench("virtual call 1k", 0, function()
	local a = 0.0
	for i = 1, #vShapes do a = a + vShapes[i]:area() end
	sink = sink + a
end)

bench("struct with string field 1k", 0, function()
	local s = 0
	local h = { t = { name = "ab", n = 0 } }
	for i = 0, 999 do
		h.t = { name = taggedNames[i % 2 + 1], n = i }
		s = s + #h.t.name + h.t.n
	end
	sink = sink + s
end)

bench("struct with string element 1k", 0, function()
	local s = 0
	local a = { { name = "ab", n = 0 }, { name = "cd", n = 1 } }
	for i = 0, 999 do
		a[i % 2 + 1] = { name = taggedNames[i % 2 + 1], n = i }
		s = s + #a[i % 2 + 1].name + a[(i + 1) % 2 + 1].n
	end
	sink = sink + s
end)

bench("struct mutated through ref 1k", 0, function()
	local function tally(r, i)
		r.hits = r.hits + 1
		r.total = r.total + i
	end
	local s = 0
	for i = 0, 999 do
		local t = { hits = i, total = 0 }
		tally(t, i)
		s = s + t.hits + t.total
	end
	sink = sink + s
end)

bench("scalar struct field 1k", 0, function()
	local h, s = pairHolder, 0
	for i = 0, 999 do
		h.p = { x = i, y = i + 1 }
		s = s + h.p.x + h.p.y
	end
	sink = sink + s
end)

bench("scalar struct field part 1k", 0, function()
	local h, s = pairHolder, 0
	for i = 0, 999 do
		h.p.x = i
		s = s + h.p.x
	end
	sink = sink + s
end)

if sink < 0 then print("unreachable", sink) end
