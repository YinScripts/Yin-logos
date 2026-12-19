--// YinDibujo_v04.lua
--// Catalogo de dibujos para el juego de dibujo (DrawMe). Solo cliente (ejecutor).
--// Flujo: eliges un PNG del catalogo -> se convierte a buffer RGBA 512x512 -> se envia como tu dibujo (PlayerHasSubmitted).

local CONFIG = {
	REPO = "YinScripts/Yin-logos",       -- "usuario/repositorio" (donde estan los PNG)
	BRANCH = "main",
	FOLDER = "dibujos",     -- carpeta dentro del repo, "" = raiz
	TOKEN = "",      -- solo si el repo es privado
	CANVAS = 512,    -- tamano del buffer (el juego usa 512x512)
	CANVAS_SIZE_MODE = "vector2", -- "number" o "vector2": tipo de CanvasSize por defecto (el juego real usa Vector2, visto en el log)
}

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local AssetService = game:GetService("AssetService")
local UIS = game:GetService("UserInputService")
local LP = Players.LocalPlayer
local N = CONFIG.CANVAS

if getgenv and getgenv().YinDibujoGui then
	pcall(function() getgenv().YinDibujoGui:Destroy() end)
end

-- ================= LOG =================
local logLines = {}
local logLabel, logScroll
local function log(msg)
	local line = "[" .. os.date("%H:%M:%S") .. "] " .. tostring(msg)
	table.insert(logLines, line)
	if #logLines > 250 then table.remove(logLines, 1) end
	if logLabel then
		logLabel.Text = table.concat(logLines, "\n")
		task.defer(function()
			if logScroll then logScroll.CanvasPosition = Vector2.new(0, 1000000) end
		end)
	end
end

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
	local h = { ["User-Agent"] = "YinDibujo" }
	if CONFIG.TOKEN ~= "" then h["Authorization"] = "token " .. CONFIG.TOKEN end
	return h
end

local function fetchCatalog()
	if CONFIG.REPO == "" then
		log("Falta CONFIG.REPO (usuario/repositorio)")
		return {}
	end
	local url = "https://api.github.com/repos/" .. CONFIG.REPO .. "/contents/" .. CONFIG.FOLDER .. "?ref=" .. CONFIG.BRANCH
	local body, err = httpGet(url, ghHeaders())
	if not body then
		log("Catalogo: " .. tostring(err))
		return {}
	end
	local ok, data = pcall(function() return HttpService:JSONDecode(body) end)
	if not ok or type(data) ~= "table" then
		log("Catalogo: respuesta no valida")
		return {}
	end
	if data.message then
		log("GitHub: " .. tostring(data.message))
		return {}
	end
	local list = {}
	for _, e in ipairs(data) do
		if e.type == "file" and string.lower(e.name):match("%.png$") and e.download_url then
			table.insert(list, { name = e.name:gsub("%.[Pp][Nn][Gg]$", ""), url = e.download_url })
		end
	end
	table.sort(list, function(a, b) return a.name < b.name end)
	log("Catalogo: " .. #list .. " imagenes")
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

-- ================= ENVIO =================
local learnedCanvas = nil
local hooked = {}

local function timed(fn, secs)
	local done, res = false, nil
	local th = task.spawn(function()
		local ok, r = pcall(fn)
		if ok then res = r end
		done = true
	end)
	local t0 = os.clock()
	while not done and os.clock() - t0 < secs do task.wait(0.05) end
	if not done then
		pcall(task.cancel, th)
		return nil, "timeout"
	end
	return res
end

local function getRound()
	local ok, DS = pcall(function()
		local Gold = require(game:GetService("ReplicatedFirst"):WaitForChild("Gold", 5))
		return Gold:GetService("DualService")
	end)
	if not ok or type(DS) ~= "table" or type(DS.ActiveInstances) ~= "table" then
		log("DualService no disponible: " .. tostring(DS))
		return nil
	end
	local names = {}
	for _, inst in pairs(DS.ActiveInstances) do
		table.insert(names, tostring(inst.InstanceName))
		if inst.InstanceName == "DrawMe" and not inst.Destroyed then
			return inst
		end
	end
	log("No hay ronda DrawMe activa. Instancias: " .. (#names > 0 and table.concat(names, ", ") or "ninguna"))
	return nil
end

local function describe(v)
	if typeof(v) == "table" then
		local parts = {}
		for k, x in pairs(v) do
			table.insert(parts, tostring(k) .. "=" .. typeof(x))
		end
		return "table{" .. table.concat(parts, ",") .. "}"
	end
	return typeof(v)
end

local function sendBuffer(buf)
	local inst = getRound()
	if not inst then return false end
	local group = inst.ManaGroup
	local obj = timed(function() return group.get("PlayerHasSubmitted", inst.IsDestroyed) end, 5)
	if not obj then
		log("No encontre PlayerHasSubmitted en la ronda (timeout)")
		return false
	end
	local phase = timed(function() return group.get("Phase", inst.IsDestroyed):Get() end, 3)
	log("Fase: " .. (type(phase) == "table" and tostring(phase.Action) or typeof(phase)))
	log("DBG1 antes hook")
	if not hooked[inst.InstanceId] then
		hooked[inst.InstanceId] = true
		pcall(function()
			obj:Changed(function(v)
				if type(v) == "table" and v.CanvasSize ~= nil then
					learnedCanvas = v.CanvasSize
					log("Aprendi CanvasSize: " .. typeof(v.CanvasSize) .. " = " .. tostring(v.CanvasSize))
				end
			end)
		end)
	end
	log("DBG2 despues hook")
	local cs = learnedCanvas
	local how = "aprendido"
	if cs == nil then
		how = "por defecto"
		if CONFIG.CANVAS_SIZE_MODE == "vector2" then cs = Vector2.new(N, N) else cs = N end
	end
	log("CanvasSize " .. typeof(cs) .. " (" .. how .. "), buffer " .. buffer.len(buf) .. " bytes")
	local payload = { CanvasSize = cs, PixelsBuffer = buf, SubmitTime = workspace:GetServerTimeNow() }
	local function trace(e) return tostring(e) .. "\n" .. debug.traceback() end
	local getId = getthreadidentity or get_thread_identity or getidentity or (syn and syn.get_thread_identity)
	local setId = setthreadidentity or set_thread_identity or setidentity or (syn and syn.set_thread_identity)
	local origId = nil
	if getId then
		local okId, v = pcall(getId)
		origId = okId and v or nil
	end
	log("Identidad del hilo: " .. tostring(origId))
	local ok, err = xpcall(function() obj:Set(payload) end, trace)
	if not ok then
		log("Error en Set: " .. tostring(err))
		if setId and string.find(tostring(err), "capability") then
			for _, id in ipairs({ 2, 8 }) do
				pcall(setId, id)
				log("Reintento con identidad " .. id)
				ok, err = xpcall(function() obj:Set(payload) end, trace)
				if ok then break end
				log("Fallo: " .. tostring(err))
			end
			if origId then pcall(setId, origId) end
		end
	end
	if not ok then return false end
	task.wait(0.5)
	local okg, v = pcall(function() return obj:Get() end)
	log("Set hecho. Get ahora -> " .. (okg and describe(v) or tostring(v)))
	return true
end

-- ================= GUI =================
local function getGuiParent()
	if gethui then
		local ok, g = pcall(gethui)
		if ok and g then return g end
	end
	local ok = pcall(function() return game:GetService("CoreGui"):GetChildren() end)
	if ok then return game:GetService("CoreGui") end
	return LP:WaitForChild("PlayerGui")
end

local function mk(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props) do o[k] = v end
	if parent then o.Parent = parent end
	return o
end

local gui = mk("ScreenGui", { Name = "YinDibujo", ResetOnSpawn = false, DisplayOrder = 999, IgnoreGuiInset = true }, getGuiParent())
if getgenv then getgenv().YinDibujoGui = gui end

local main = mk("Frame", {
	Size = UDim2.fromOffset(250, 344), Position = UDim2.fromOffset(20, 60),
	BackgroundColor3 = Color3.fromRGB(24, 24, 30), BorderSizePixel = 0,
}, gui)
mk("UICorner", { CornerRadius = UDim.new(0, 8) }, main)

local title = mk("Frame", { Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = Color3.fromRGB(40, 40, 52), BorderSizePixel = 0 }, main)
mk("UICorner", { CornerRadius = UDim.new(0, 8) }, title)
mk("TextLabel", {
	Size = UDim2.new(1, -70, 1, 0), Position = UDim2.fromOffset(10, 0), BackgroundTransparency = 1,
	Text = "Yin Dibujos", TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 14,
	TextXAlignment = Enum.TextXAlignment.Left,
}, title)
local btnMin = mk("TextButton", {
	Size = UDim2.fromOffset(28, 22), Position = UDim2.new(1, -62, 0, 4), BackgroundColor3 = Color3.fromRGB(70, 70, 90),
	Text = "-", TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 16, BorderSizePixel = 0,
}, title)
mk("UICorner", { CornerRadius = UDim.new(0, 5) }, btnMin)
local btnClose = mk("TextButton", {
	Size = UDim2.fromOffset(28, 22), Position = UDim2.new(1, -32, 0, 4), BackgroundColor3 = Color3.fromRGB(150, 50, 50),
	Text = "X", TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 13, BorderSizePixel = 0,
}, title)
mk("UICorner", { CornerRadius = UDim.new(0, 5) }, btnClose)

local body = mk("Frame", { Size = UDim2.new(1, 0, 1, -30), Position = UDim2.fromOffset(0, 30), BackgroundTransparency = 1 }, main)

local status = mk("TextLabel", {
	Size = UDim2.new(1, -16, 0, 18), Position = UDim2.fromOffset(8, 4), BackgroundTransparency = 1,
	Text = "Listo", TextColor3 = Color3.fromRGB(180, 220, 255), Font = Enum.Font.Gotham, TextSize = 12,
	TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
}, body)

local listFrame = mk("ScrollingFrame", {
	Size = UDim2.fromOffset(234, 88), Position = UDim2.fromOffset(8, 24), BackgroundColor3 = Color3.fromRGB(32, 32, 40),
	BorderSizePixel = 0, ScrollBarThickness = 4, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
}, body)
mk("UIListLayout", { Padding = UDim.new(0, 2) }, listFrame)

local preview = mk("ImageLabel", {
	Size = UDim2.fromOffset(84, 84), Position = UDim2.fromOffset(8, 118), BackgroundColor3 = Color3.fromRGB(235, 235, 235),
	BorderSizePixel = 0, ScaleType = Enum.ScaleType.Fit,
}, body)

local function button(text, x, y, color)
	local b = mk("TextButton", {
		Size = UDim2.fromOffset(70, 40), Position = UDim2.fromOffset(x, y), BackgroundColor3 = color,
		Text = text, TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 12, BorderSizePixel = 0,
	}, body)
	mk("UICorner", { CornerRadius = UDim.new(0, 5) }, b)
	return b
end
local bReload = button("Recargar", 98, 118, Color3.fromRGB(60, 90, 160))
local bSend = button("Enviar", 172, 118, Color3.fromRGB(50, 140, 80))
local bClear = button("Limpiar", 98, 162, Color3.fromRGB(110, 110, 120))
local bCopy = button("Copy", 172, 162, Color3.fromRGB(150, 110, 40))

logScroll = mk("ScrollingFrame", {
	Size = UDim2.new(1, -16, 0, 96), Position = UDim2.fromOffset(8, 210), BackgroundColor3 = Color3.fromRGB(14, 14, 18),
	BorderSizePixel = 0, ScrollBarThickness = 4, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
}, body)
logLabel = mk("TextLabel", {
	Size = UDim2.new(1, -6, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, Position = UDim2.fromOffset(3, 2), BackgroundTransparency = 1,
	Text = "", TextColor3 = Color3.fromRGB(200, 255, 200), Font = Enum.Font.Code, TextSize = 11, TextWrapped = true,
	TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
}, logScroll)

-- mover ventana
do
	local dragging, dragStart, startPos
	title.InputBegan:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
			dragging, dragStart, startPos = true, i.Position, main.Position
			i.Changed:Connect(function()
				if i.UserInputState == Enum.UserInputState.End then dragging = false end
			end)
		end
	end)
	UIS.InputChanged:Connect(function(i)
		if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
			local d = i.Position - dragStart
			main.Position = UDim2.fromOffset(startPos.X.Offset + d.X, startPos.Y.Offset + d.Y)
		end
	end)
end

local minimized = false
btnMin.MouseButton1Click:Connect(function()
	minimized = not minimized
	body.Visible = not minimized
	main.Size = minimized and UDim2.fromOffset(250, 30) or UDim2.fromOffset(250, 344)
end)
btnClose.MouseButton1Click:Connect(function() gui:Destroy() end)

-- ================= LOGICA =================
local catalog = {}
local selected = nil
local cache = {}
local cacheOrder = {}
local busy = false
local previewImg = nil

local function setStatus(t) status.Text = t end

local function runBusy(fn)
	if busy then return end
	busy = true
	task.spawn(function()
		local ok, err = xpcall(fn, function(e) return tostring(e) .. "\n" .. debug.traceback() end)
		if not ok then
			log("Error: " .. tostring(err))
			setStatus("Error (revisa el log)")
		end
		busy = false
	end)
end

local function showPreview(buf)
	if previewImg then
		pcall(function() previewImg:Destroy() end)
		previewImg = nil
	end
	local ok, err = pcall(function()
		local img = AssetService:CreateEditableImage({ Size = Vector2.new(N, N) })
		img:WritePixelsBuffer(Vector2.zero, img.Size, buf)
		previewImg = img
		preview.ImageContent = Content.fromObject(img)
	end)
	if not ok then log("Vista previa: " .. tostring(err)) end
end

local function loadBuffer(item)
	if cache[item.name] then return cache[item.name] end
	setStatus("Descargando " .. item.name .. "...")
	local data, err = httpGet(item.url, ghHeaders())
	if not data then
		log("Descarga fallo: " .. tostring(err))
		return nil
	end
	log("Descargado " .. item.name .. " (" .. #data .. " bytes)")
	setStatus("Procesando " .. item.name .. "...")
	local t0 = os.clock()
	local ok, res = pcall(function()
		local png = decodePNG(data)
		if png.w > N * 2 or png.h > N * 2 then
			log("Aviso: imagen grande (" .. png.w .. "x" .. png.h .. "), mejor 512x512 o menos")
		end
		log("PNG " .. png.w .. "x" .. png.h)
		return toCanvas(png)
	end)
	if not ok then
		log("Error PNG: " .. tostring(res))
		return nil
	end
	log(string.format("Listo en %.1fs", os.clock() - t0))
	cache[item.name] = res
	table.insert(cacheOrder, item.name)
	if #cacheOrder > 4 then
		cache[table.remove(cacheOrder, 1)] = nil
	end
	return res
end

local function selectItem(item)
	if busy then return end
	selected = item
	runBusy(function()
		local buf = loadBuffer(item)
		if buf and selected == item then
			showPreview(buf)
			setStatus("Seleccionado: " .. item.name)
		else
			setStatus("No se pudo cargar " .. item.name)
		end
	end)
end

local function rebuildList()
	for _, c in ipairs(listFrame:GetChildren()) do
		if c:IsA("TextButton") then c:Destroy() end
	end
	for _, item in ipairs(catalog) do
		local b = mk("TextButton", {
			Size = UDim2.new(1, -6, 0, 24), BackgroundColor3 = Color3.fromRGB(50, 50, 64), Text = item.name,
			TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.Gotham, TextSize = 12, BorderSizePixel = 0,
			TextTruncate = Enum.TextTruncate.AtEnd,
		}, listFrame)
		mk("UICorner", { CornerRadius = UDim.new(0, 4) }, b)
		b.MouseButton1Click:Connect(function() selectItem(item) end)
	end
end

local function reload()
	runBusy(function()
		setStatus("Cargando catalogo...")
		catalog = fetchCatalog()
		rebuildList()
		setStatus(#catalog .. " imagenes")
	end)
end

bReload.MouseButton1Click:Connect(reload)
bClear.MouseButton1Click:Connect(function()
	logLines = {}
	logLabel.Text = ""
end)
bCopy.MouseButton1Click:Connect(function()
	local clip = setclipboard or toclipboard or (Clipboard and Clipboard.set)
	if clip then
		pcall(clip, table.concat(logLines, "\n"))
		setStatus("Log copiado")
	else
		setStatus("Tu ejecutor no tiene setclipboard")
	end
end)
bSend.MouseButton1Click:Connect(function()
	if busy then return end
	if not selected then
		log("Elige una imagen primero")
		return
	end
	runBusy(function()
		local buf = loadBuffer(selected)
		if buf then
			setStatus("Enviando...")
			local ok = sendBuffer(buf)
			setStatus(ok and "Enviado (revisa el log)" or "No se pudo enviar (revisa el log)")
		else
			setStatus("No se pudo cargar la imagen")
		end
	end)
end)

log("YinDibujo v04 listo")
reload()
