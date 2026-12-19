--// YinCalco.lua
--// Calco para dibujar: muestra una imagen del catalogo (GitHub) sobre el juego, con flechas para cambiar,
--// mover, fijar (no estorba al dibujar) y ajustar la transparencia. Solo cliente (ejecutor).
--// El area de la imagen mide 262x262, igual que el marco donde se dibuja.

local CONFIG = {
	REPO = "YinScripts/Yin-logos",
	BRANCH = "main",
	FOLDER = "calco",   -- carpeta del repo con los PNG del calco
	TOKEN = "",         -- solo si el repo es privado
	SIZE = 262,         -- lado del area de la imagen (igual al marco de dibujo)
	OPACIDAD = 0.5,     -- opacidad inicial (0.1 a 1)
}

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local AssetService = game:GetService("AssetService")
local UIS = game:GetService("UserInputService")
local LP = Players.LocalPlayer
local N = 512 -- tamano interno del buffer de la imagen

local genv = (getgenv and getgenv()) or _G
if genv.YinCalcoStop then pcall(genv.YinCalcoStop) end

local function log(msg) end -- sin log en pantalla (se puede ver con print)

local lastYield = os.clock()
local function maybeYield()
	if os.clock() - lastYield > 0.01 then
		task.wait()
		lastYield = os.clock()
	end
end

-- ================= HTTP =================
local function httpGet(url, headers)
	local req = request or http_request or (syn and syn.request) or (http and http.request)
	if req then
		local ok, res = pcall(req, { Url = url, Method = "GET", Headers = headers or {} })
		if not ok then return nil, tostring(res) end
		if res.StatusCode and res.StatusCode ~= 200 then return nil, "HTTP " .. tostring(res.StatusCode) end
		return res.Body
	end
	local ok, body = pcall(function() return game:HttpGet(url) end)
	if ok then return body end
	return nil, tostring(body)
end

local function ghHeaders()
	local h = { ["User-Agent"] = "YinCalco" }
	if CONFIG.TOKEN ~= "" then h["Authorization"] = "token " .. CONFIG.TOKEN end
	return h
end

local function fetchCatalog()
	local url = "https://api.github.com/repos/" .. CONFIG.REPO .. "/contents/" .. CONFIG.FOLDER .. "?ref=" .. CONFIG.BRANCH
	local body, err = httpGet(url, ghHeaders())
	if not body then return {}, tostring(err) end
	local ok, data = pcall(function() return HttpService:JSONDecode(body) end)
	if not ok or type(data) ~= "table" then return {}, "respuesta no valida" end
	if data.message then return {}, tostring(data.message) end
	local list = {}
	for _, e in ipairs(data) do
		if e.type == "file" and string.lower(e.name):match("%.png$") and e.download_url then
			table.insert(list, { name = e.name:gsub("%.[Pp][Nn][Gg]$", ""), url = e.download_url })
		end
	end
	table.sort(list, function(a, b) return a.name < b.name end)
	return list
end

-- ================= PNG (inflate + unfilter) =================
local LB = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 }
local LE = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DB = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }
local DE = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
local ORD = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

local function construct(lens, off, n)
	local count = {}
	for i = 0, 15 do count[i] = 0 end
	for i = 1, n do
		local l = lens[off + i]
		count[l] += 1
	end
	local offs = {}
	offs[1] = 0
	for i = 1, 14 do offs[i + 1] = offs[i] + count[i] end
	local symbol = {}
	for i = 1, n do
		local l = lens[off + i]
		if l ~= 0 then
			symbol[offs[l] + 1] = i - 1
			offs[l] += 1
		end
	end
	return { count = count, symbol = symbol }
end

local fixedLit, fixedDist
local function getFixed()
	if not fixedLit then
		local ls = {}
		for i = 1, 144 do ls[i] = 8 end
		for i = 145, 256 do ls[i] = 9 end
		for i = 257, 280 do ls[i] = 7 end
		for i = 281, 288 do ls[i] = 8 end
		fixedLit = construct(ls, 0, 288)
		local ds = {}
		for i = 1, 30 do ds[i] = 5 end
		fixedDist = construct(ds, 0, 30)
	end
	return fixedLit, fixedDist
end

local function inflate(src, pos, outLen)
	local out = buffer.create(outLen)
	local op = 0
	local bitbuf, bitcnt = 0, 0
	local byte = string.byte
	local band, rshift, lshift, bor = bit32.band, bit32.rshift, bit32.lshift, bit32.bor
	local wr, rd = buffer.writeu8, buffer.readu8

	local function bits(n)
		while bitcnt < n do
			local b = byte(src, pos)
			if not b then error("zlib cortado") end
			pos += 1
			bitbuf = bor(bitbuf, lshift(b, bitcnt))
			bitcnt += 8
		end
		local v = band(bitbuf, lshift(1, n) - 1)
		bitbuf = rshift(bitbuf, n)
		bitcnt -= n
		return v
	end

	local function decode(h)
		local count, symbol = h.count, h.symbol
		local code, first, index = 0, 0, 0
		for len = 1, 15 do
			if bitcnt == 0 then
				local b = byte(src, pos)
				if not b then error("zlib cortado") end
				pos += 1
				bitbuf = b
				bitcnt = 8
			end
			code = bor(code, band(bitbuf, 1))
			bitbuf = rshift(bitbuf, 1)
			bitcnt -= 1
			local c = count[len]
			if code - c < first then
				return symbol[index + (code - first) + 1]
			end
			index += c
			first = lshift(first + c, 1)
			code = lshift(code, 1)
		end
		error("huffman invalido")
	end

	local ticks = 0
	while true do
		local last = bits(1)
		local t = bits(2)
		if t == 0 then
			bitbuf, bitcnt = 0, 0
			local len = byte(src, pos) + byte(src, pos + 1) * 256
			pos += 4
			for i = 0, len - 1 do
				wr(out, op, byte(src, pos + i))
				op += 1
			end
			pos += len
		elseif t == 3 then
			error("bloque zlib invalido")
		else
			local lc, dc
			if t == 1 then
				lc, dc = getFixed()
			else
				local nl = bits(5) + 257
				local nd = bits(5) + 1
				local nc = bits(4) + 4
				local cl = {}
				for i = 1, 19 do cl[i] = 0 end
				for i = 1, nc do cl[ORD[i] + 1] = bits(3) end
				local hc = construct(cl, 0, 19)
				local ls = {}
				local total = nl + nd
				local cnt = 0
				while cnt < total do
					local s = decode(hc)
					if s < 16 then
						cnt += 1
						ls[cnt] = s
					else
						local rep, val
						if s == 16 then
							rep = 3 + bits(2)
							val = ls[cnt]
						elseif s == 17 then
							rep = 3 + bits(3)
							val = 0
						else
							rep = 11 + bits(7)
							val = 0
						end
						for _ = 1, rep do
							cnt += 1
							ls[cnt] = val
						end
					end
				end
				lc = construct(ls, 0, nl)
				dc = construct(ls, nl, nd)
			end
			while true do
				local s = decode(lc)
				if s < 256 then
					wr(out, op, s)
					op += 1
				elseif s == 256 then
					break
				else
					s -= 257
					local len = LB[s + 1] + bits(LE[s + 1])
					local d = decode(dc)
					local dist = DB[d + 1] + bits(DE[d + 1])
					for _ = 1, len do
						wr(out, op, rd(out, op - dist))
						op += 1
					end
				end
				ticks += 1
				if ticks >= 4096 then
					ticks = 0
					maybeYield()
				end
			end
		end
		if last == 1 then break end
	end
	return out
end

local function u32be(s, p)
	local a, b, c, d = string.byte(s, p, p + 3)
	return a * 16777216 + b * 65536 + c * 256 + d
end

local function decodePNG(data)
	if string.sub(data, 1, 8) ~= "\137PNG\r\n\26\n" then
		error("no es un PNG valido (firma incorrecta)")
	end
	local p = 9
	local w, h, bd, ct, il
	local plte, trns
	local idat = {}
	while p <= #data do
		local ln = u32be(data, p)
		local ty = string.sub(data, p + 4, p + 7)
		local body = string.sub(data, p + 8, p + 7 + ln)
		p += 12 + ln
		if ty == "IHDR" then
			w = u32be(body, 1)
			h = u32be(body, 5)
			bd = string.byte(body, 9)
			ct = string.byte(body, 10)
			il = string.byte(body, 13)
		elseif ty == "PLTE" then
			plte = body
		elseif ty == "tRNS" then
			trns = body
		elseif ty == "IDAT" then
			table.insert(idat, body)
		elseif ty == "IEND" then
			break
		end
	end
	if not w then error("PNG sin IHDR") end
	if il ~= 0 then error("PNG entrelazado (interlaced) no soportado: guardalo sin entrelazado") end
	local chMap = { [0] = 1, [2] = 3, [3] = 1, [4] = 2, [6] = 4 }
	local ch = chMap[ct]
	if not ch then error("tipo de color PNG no soportado: " .. tostring(ct)) end
	if bd ~= 8 and bd ~= 16 and not ((ct == 0 or ct == 3) and (bd == 1 or bd == 2 or bd == 4)) then
		error("profundidad PNG no soportada: " .. tostring(bd))
	end
	local z = table.concat(idat)
	local cmf, flg = string.byte(z, 1, 2)
	if not cmf or cmf % 16 ~= 8 or flg % 64 >= 32 then error("cabecera zlib no soportada") end

	local stride = (w * ch * bd + 7) // 8
	local bpp = math.max(1, (ch * bd) // 8)
	local rowSize = stride + 1
	local raw = inflate(z, 3, rowSize * h)
	local rd, wr = buffer.readu8, buffer.writeu8

	for y = 0, h - 1 do
		local base = y * rowSize
		local f = rd(raw, base)
		local cur = base + 1
		local prev = cur - rowSize
		if f == 1 then
			for x = bpp, stride - 1 do
				wr(raw, cur + x, (rd(raw, cur + x) + rd(raw, cur + x - bpp)) % 256)
			end
		elseif f == 2 then
			if y > 0 then
				for x = 0, stride - 1 do
					wr(raw, cur + x, (rd(raw, cur + x) + rd(raw, prev + x)) % 256)
				end
			end
		elseif f == 3 then
			for x = 0, stride - 1 do
				local a = (x >= bpp) and rd(raw, cur + x - bpp) or 0
				local b = (y > 0) and rd(raw, prev + x) or 0
				wr(raw, cur + x, (rd(raw, cur + x) + (a + b) // 2) % 256)
			end
		elseif f == 4 then
			for x = 0, stride - 1 do
				local a = (x >= bpp) and rd(raw, cur + x - bpp) or 0
				local b = (y > 0) and rd(raw, prev + x) or 0
				local c = (y > 0 and x >= bpp) and rd(raw, prev + x - bpp) or 0
				local pp = a + b - c
				local pa, pb, pc = math.abs(pp - a), math.abs(pp - b), math.abs(pp - c)
				local pr
				if pa <= pb and pa <= pc then pr = a elseif pb <= pc then pr = b else pr = c end
				wr(raw, cur + x, (rd(raw, cur + x) + pr) % 256)
			end
		elseif f ~= 0 then
			error("filtro PNG invalido: " .. tostring(f))
		end
		maybeYield()
	end

	local byte = string.byte
	local function sample(x, y)
		local base = y * rowSize + 1
		local s1, s2, s3, s4
		if bd == 8 then
			local o = base + x * ch
			s1 = rd(raw, o)
			if ch >= 2 then s2 = rd(raw, o + 1) end
			if ch >= 3 then s3 = rd(raw, o + 2) end
			if ch >= 4 then s4 = rd(raw, o + 3) end
		elseif bd == 16 then
			local o = base + x * ch * 2
			s1 = rd(raw, o)
			if ch >= 2 then s2 = rd(raw, o + 2) end
			if ch >= 3 then s3 = rd(raw, o + 4) end
			if ch >= 4 then s4 = rd(raw, o + 6) end
		else
			local bit = x * bd
			local bv = rd(raw, base + (bit // 8))
			local sh = 8 - bd - (bit % 8)
			s1 = bit32.band(bit32.rshift(bv, sh), bit32.lshift(1, bd) - 1)
		end
		if ct == 0 then
			local g = s1
			if bd < 8 then g = s1 * 255 // (bit32.lshift(1, bd) - 1) end
			local a = 255
			if trns and bd == 8 and #trns >= 2 and s1 == byte(trns, 2) then a = 0 end
			return g, g, g, a
		elseif ct == 2 then
			local a = 255
			if trns and bd == 8 and #trns >= 6 and s1 == byte(trns, 2) and s2 == byte(trns, 4) and s3 == byte(trns, 6) then a = 0 end
			return s1, s2, s3, a
		elseif ct == 3 then
			if not plte then error("PNG con paleta sin PLTE") end
			local a = 255
			if trns and s1 < #trns then a = byte(trns, s1 + 1) end
			return byte(plte, s1 * 3 + 1), byte(plte, s1 * 3 + 2), byte(plte, s1 * 3 + 3), a
		elseif ct == 4 then
			return s1, s1, s1, s2
		end
		return s1, s2, s3, s4
	end
	return { w = w, h = h, sample = sample }
end

-- PNG -> buffer RGBA NxN (centrado, sin deformar; lo vacio queda blanco con alpha 0, igual que el lienzo en blanco del juego)
local function toCanvas(png)
	local out = buffer.fromstring(string.rep("\255\255\255\0", N * N))
	local w, h = png.w, png.h
	local s = math.min(N / w, N / h)
	local dw = math.max(1, math.floor(w * s + 0.5))
	local dh = math.max(1, math.floor(h * s + 0.5))
	if dw > N then dw = N end
	if dh > N then dh = N end
	local offx = (N - dw) // 2
	local offy = (N - dh) // 2
	local sample = png.sample
	local floor = math.floor
	local wu32 = buffer.writeu32
	for oy = 0, dh - 1 do
		for ox = 0, dw - 1 do
			local r, g, b, a
			if w == dw and h == dh then
				r, g, b, a = sample(ox, oy)
			else
				local u = (ox + 0.5) / s - 0.5
				local v = (oy + 0.5) / s - 0.5
				if u < 0 then u = 0 elseif u > w - 1 then u = w - 1 end
				if v < 0 then v = 0 elseif v > h - 1 then v = h - 1 end
				local x0, y0 = floor(u), floor(v)
				local x1, y1 = math.min(x0 + 1, w - 1), math.min(y0 + 1, h - 1)
				local fx, fy = u - x0, v - y0
				local A, R, G, B = 0, 0, 0, 0
				for k = 1, 4 do
					local sx, sy, wt
					if k == 1 then sx, sy, wt = x0, y0, (1 - fx) * (1 - fy)
					elseif k == 2 then sx, sy, wt = x1, y0, fx * (1 - fy)
					elseif k == 3 then sx, sy, wt = x0, y1, (1 - fx) * fy
					else sx, sy, wt = x1, y1, fx * fy end
					if wt > 0 then
						local pr, pg, pb, pa = sample(sx, sy)
						local wa = wt * pa
						A += wa
						R += wa * pr
						G += wa * pg
						B += wa * pb
					end
				end
				if A > 0 then
					r, g, b, a = floor(R / A + 0.5), floor(G / A + 0.5), floor(B / A + 0.5), floor(A + 0.5)
				else
					r, g, b, a = 255, 255, 255, 0
				end
			end
			local o = ((offy + oy) * N + (offx + ox)) * 4
			if a == 0 then
				wu32(out, o, 0x00FFFFFF)
			else
				wu32(out, o, r + g * 256 + b * 65536 + a * 16777216)
			end
		end
		maybeYield()
	end
	return out
end

-- ================= GUI =================
local S = CONFIG.SIZE
local ARW = 28   -- ancho de las flechas
local BARH = 28  -- alto de la barra
local conns = {}
local function track(c) conns[#conns + 1] = c; return c end

local function getGuiParent()
	if gethui then
		local ok, g = pcall(gethui)
		if ok and g then return g end
	end
	return game:GetService("CoreGui")
end

local function mk(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props) do o[k] = v end
	o.Parent = parent
	return o
end

local gui = mk("ScreenGui", { Name = "YinCalco", ResetOnSpawn = false, DisplayOrder = 998, IgnoreGuiInset = true }, getGuiParent())

local root = mk("Frame", {
	Name = "Root", Size = UDim2.fromOffset(S + ARW * 2, S + BARH), Position = UDim2.fromOffset(20, 20),
	BackgroundTransparency = 1, BorderSizePixel = 0, Active = false,
}, gui)

-- area de la imagen: 262x262 exactos
local holder = mk("Frame", {
	Name = "Imagen", Size = UDim2.fromOffset(S, S), Position = UDim2.fromOffset(ARW, 0),
	BackgroundTransparency = 1, BorderSizePixel = 0, Active = false,
}, root)
local img = mk("ImageLabel", {
	Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, Active = false,
	ScaleType = Enum.ScaleType.Stretch, ImageTransparency = 1 - CONFIG.OPACIDAD,
}, holder)
mk("UIStroke", { Color = Color3.fromRGB(255, 255, 255), Thickness = 1, Transparency = 0.6 }, holder)

-- zona para arrastrar sobre la imagen (solo cuando NO esta fija)
local dragZone = mk("TextButton", {
	Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "", AutoButtonColor = false, Active = true, ZIndex = 5,
}, holder)

local function arrow(text, x)
	return mk("TextButton", {
		Size = UDim2.fromOffset(ARW, 64), Position = UDim2.fromOffset(x, (S - 64) // 2),
		BackgroundColor3 = Color3.fromRGB(30, 30, 40), BackgroundTransparency = 0.15, BorderSizePixel = 0,
		Text = text, TextColor3 = Color3.new(1, 1, 1), TextSize = 22, Font = Enum.Font.GothamBold, ZIndex = 6,
	}, root)
end
local bPrev = arrow("<", 0)
local bNext = arrow(">", ARW + S)

local bar = mk("Frame", {
	Size = UDim2.fromOffset(S + ARW * 2, BARH), Position = UDim2.fromOffset(0, S),
	BackgroundColor3 = Color3.fromRGB(30, 30, 40), BackgroundTransparency = 0.1, BorderSizePixel = 0, ZIndex = 6,
}, root)

local function barBtn(text, x, w, color)
	return mk("TextButton", {
		Size = UDim2.fromOffset(w, BARH - 8), Position = UDim2.fromOffset(x, 4),
		BackgroundColor3 = color or Color3.fromRGB(60, 60, 78), BorderSizePixel = 0,
		Text = text, TextColor3 = Color3.new(1, 1, 1), TextSize = 12, Font = Enum.Font.GothamBold, ZIndex = 7,
	}, bar)
end
local handle = barBtn("Mover", 4, 46, Color3.fromRGB(70, 70, 90))
local counter = mk("TextLabel", {
	Size = UDim2.fromOffset(34, BARH), Position = UDim2.fromOffset(54, 0), BackgroundTransparency = 1,
	Text = "0/0", TextColor3 = Color3.fromRGB(210, 210, 220), TextSize = 12, Font = Enum.Font.Gotham, ZIndex = 7,
}, bar)
local bLock = barBtn("Fijar", 90, 44, Color3.fromRGB(50, 140, 80))
local bFit = barBtn("Marco", 138, 46, Color3.fromRGB(60, 90, 160))
local bClose = barBtn("X", S + ARW * 2 - 28, 24, Color3.fromRGB(150, 50, 50))

local sliderX = 188
local sliderW = S + ARW * 2 - 28 - 6 - sliderX
local track_ = mk("Frame", {
	Size = UDim2.fromOffset(sliderW, 6), Position = UDim2.fromOffset(sliderX, (BARH - 6) // 2),
	BackgroundColor3 = Color3.fromRGB(80, 80, 98), BorderSizePixel = 0, ZIndex = 7,
}, bar)
local knob = mk("Frame", {
	Size = UDim2.fromOffset(12, 18), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5),
	BackgroundColor3 = Color3.fromRGB(240, 240, 250), BorderSizePixel = 0, ZIndex = 8,
}, track_)
local hit = mk("TextButton", {
	Size = UDim2.fromOffset(sliderW + 12, BARH), Position = UDim2.fromOffset(sliderX - 6, 0),
	BackgroundTransparency = 1, Text = "", ZIndex = 9,
}, bar)

-- ---- opacidad (slider) ----
local opacidad = math.clamp(CONFIG.OPACIDAD, 0.1, 1)
local function setOpacidad(o)
	opacidad = math.clamp(o, 0.1, 1)
	img.ImageTransparency = 1 - opacidad
	knob.Position = UDim2.fromScale((opacidad - 0.1) / 0.9, 0.5)
end
setOpacidad(opacidad)

local function isPointer(i)
	return i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch
end
local function isMove(i)
	return i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch
end

local sliding = false
local function slideTo(x)
	local rel = (x - track_.AbsolutePosition.X) / math.max(1, track_.AbsoluteSize.X)
	setOpacidad(0.1 + 0.9 * math.clamp(rel, 0, 1))
end
track(hit.InputBegan:Connect(function(i)
	if isPointer(i) then
		sliding = true
		slideTo(i.Position.X)
		track(i.Changed:Connect(function() if i.UserInputState == Enum.UserInputState.End then sliding = false end end))
	end
end))
track(UIS.InputChanged:Connect(function(i)
	if sliding and isMove(i) then slideTo(i.Position.X) end
end))

-- ---- mover / fijar ----
local locked = false
local dragging, dragStart, dragOrig = false, nil, nil
local function beginDrag(i)
	dragging = true
	dragStart = i.Position
	dragOrig = root.Position
	track(i.Changed:Connect(function() if i.UserInputState == Enum.UserInputState.End then dragging = false end end))
end
track(handle.InputBegan:Connect(function(i) if isPointer(i) then beginDrag(i) end end))
track(dragZone.InputBegan:Connect(function(i) if isPointer(i) and not locked then beginDrag(i) end end))
track(UIS.InputChanged:Connect(function(i)
	if dragging and isMove(i) then
		local d = i.Position - dragStart
		root.Position = UDim2.fromOffset(dragOrig.X.Offset + d.X, dragOrig.Y.Offset + d.Y)
	end
end))

local function setLocked(v)
	locked = v
	dragZone.Visible = not v   -- fija: la imagen deja pasar los toques al juego
	bLock.Text = v and "Soltar" or "Fijar"
	bLock.BackgroundColor3 = v and Color3.fromRGB(170, 120, 40) or Color3.fromRGB(50, 140, 80)
end
track(bLock.MouseButton1Click:Connect(function() setLocked(not locked) end))

-- ---- alinear con el marco de dibujo del juego ----
local function findCanvas()
	local pg = LP:FindFirstChild("PlayerGui")
	local sg = pg and pg:FindFirstChild("ScreenGui")
	local cg = sg and sg:FindFirstChild("DrawingCanvasGuis")
	local f = cg and cg:FindFirstChild("CanvasGui")
	f = f and f:FindFirstChild("CanvasFrame")
	return f and f:FindFirstChild("Canvas")
end
track(bFit.MouseButton1Click:Connect(function()
	local c = findCanvas()
	if not c then bFit.Text = "?"; task.delay(1.5, function() bFit.Text = "Marco" end); return end
	local d = c.AbsolutePosition - holder.AbsolutePosition
	root.Position = UDim2.fromOffset(root.Position.X.Offset + d.X, root.Position.Y.Offset + d.Y)
end))

-- ---- imagenes ----
local catalog, idx = {}, 0
local cache, cacheOrder = {}, {}
local currentEI = nil
local want = 0

local function showBuffer(buf)
	if currentEI then pcall(function() currentEI:Destroy() end); currentEI = nil end
	local ok, err = pcall(function()
		local ei = AssetService:CreateEditableImage({ Size = Vector2.new(N, N) })
		ei:WritePixelsBuffer(Vector2.zero, ei.Size, buf)
		currentEI = ei
		img.ImageContent = Content.fromObject(ei)
	end)
	if not ok then counter.Text = "err" ; warn("YinCalco: " .. tostring(err)) end
end

local function loadBuffer(item)
	if cache[item.name] then return cache[item.name] end
	local data, err = httpGet(item.url, ghHeaders())
	if not data then warn("YinCalco descarga: " .. tostring(err)); return nil end
	local ok, res = pcall(function() return toCanvas(decodePNG(data)) end)
	if not ok then warn("YinCalco PNG: " .. tostring(res)); return nil end
	cache[item.name] = res
	table.insert(cacheOrder, item.name)
	if #cacheOrder > 6 then cache[table.remove(cacheOrder, 1)] = nil end
	return res
end

local function mostrar(i)
	if #catalog == 0 then return end
	idx = ((i - 1) % #catalog) + 1
	want += 1
	local mine = want
	local item = catalog[idx]
	counter.Text = idx .. "/" .. #catalog
	if not cache[item.name] then counter.Text = "..." end
	task.spawn(function()
		local buf = loadBuffer(item)
		if mine ~= want then return end
		counter.Text = idx .. "/" .. #catalog
		if buf then showBuffer(buf) else counter.Text = "error" end
	end)
end

track(bPrev.MouseButton1Click:Connect(function() mostrar(idx - 1) end))
track(bNext.MouseButton1Click:Connect(function() mostrar(idx + 1) end))

local function stop()
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	if currentEI then pcall(function() currentEI:Destroy() end) end
	pcall(function() gui:Destroy() end)
	genv.YinCalcoStop = nil
end
genv.YinCalcoStop = stop
track(bClose.MouseButton1Click:Connect(stop))

task.spawn(function()
	counter.Text = "..."
	local list, err = fetchCatalog()
	catalog = list
	if #catalog == 0 then
		counter.Text = "0/0"
		warn("YinCalco: sin imagenes (" .. tostring(err) .. ")")
		return
	end
	mostrar(1)
end)
