--[[
ApodWallpaper: NASA picture of the day as clock wallpaper.

The Lyrion plugin "ApodWallpaper" serves under /apodwallpaper/ on the Lyrion
server:
  info.txt?mac=..&machine=..  enabled, image, caption, brightness, infoTime
  <date>-<machine>.jpg        picture that covers the whole screen
The applet crops and dims the picture and draws the caption itself (two
variants: without and with text).

While the clock runs as screensaver (device on or off), the first press shows
the caption for infoTime seconds without closing the clock; a further press
behaves as usual (clock closes, device switches on).
  Touch: tap the screen
  Radio: press the knob
]]

local oo            = require("loop.simple")
local io            = require("io")
local os            = require("os")
local math          = require("math")
local string        = require("string")
local table         = require("table")

local Applet        = require("jive.Applet")
local Framework     = require("jive.ui.Framework")
local Surface       = require("jive.ui.Surface")
local Font          = require("jive.ui.Font")
local Tile          = require("jive.ui.Tile")
local Timer         = require("jive.ui.Timer")
local System        = require("jive.System")
local SocketHttp    = require("jive.net.SocketHttp")
local RequestHttp   = require("jive.net.RequestHttp")
local URL           = require("socket.url")

local jnt           = jnt
local jiveMain      = jiveMain
local appletManager = appletManager
local pcall         = pcall
local ipairs        = ipairs
local tostring      = tostring
local tonumber      = tonumber

module(..., Framework.constants)
oo.class(_M, Applet)

local INTERVAL = 15 * 60 * 1000
local CLOCK    = "Clock:openDetailedClockTransparent"
local FONT     = "fonts/FreeSans.ttf"
local TMP      = "/tmp/apodwallpaper.bmp"

-- Caption in the free strip above the clock digits
-- (digits visibly start at y=95 on the Touch, y=77 on the Radio)
local CAPTION = {
	fab4 = { size = 20, line = 23, top = 4, lines = 2 },
	baby = { size = 16, line = 19, top = 4, lines = 2 },
	jive = { size = 14, line = 17, top = 4, lines = 2 },
}


function init(self)
	self.machine = System:getMachine()
	self.mac = System:getMacAddress() or ""

	-- only after startup: the network is up, and at equal priority the most
	-- recently registered listener runs first (i.e. before ScreenSavers)
	self.startTimer = Timer(60000, function()
		if self.machine == "fab4" then
			self:_addTapListener()
		else
			self:_addKnobListener()
		end
		self:fetch()
	end, true)
	self.startTimer:start()
	self.timer = Timer(INTERVAL, function() self:fetch() end)
	self.timer:start()
	self.infoTimer = Timer(20000, function() self:hideInfo() end, true)
end


-- Lyrion server the device is currently connected to
function _server(self)
	local player = appletManager:callService("getCurrentPlayer")
	local server = player and player:getSlimServer()
	if not server then
		return nil
	end
	local ip, port = server:getIpPort()
	if not ip then
		return nil
	end
	return "http://" .. ip .. ":" .. (port or 9000), player
end


function _get(self, url, sink)
	local parsed = URL.parse(url)
	local http = SocketHttp(jnt, parsed.host, parsed.port or 80, "ApodWallpaper")
	local req = RequestHttp(function(chunk, err)
		if chunk and #chunk > 0 then
			sink(chunk)
		elseif err then
			log:warn("Fetch failed: ", url, " ", tostring(err))
		end
	end, 'GET', url)
	http:fetch(req)
end


function _parse(data)
	local info = {}
	for line in string.gmatch(data, "[^\r\n]+") do
		local k, v = string.match(line, "^([%w_]+)=(.*)$")
		if k then
			info[k] = v
		end
	end
	return info
end


function fetch(self)
	local base, player = self:_server()
	if not base then
		return
	end
	self.base = base
	self.playerId = player:getId()
	self:_get(base .. "/apodwallpaper/info.txt?mac=" .. self.mac .. "&machine=" .. self.machine,
		function(data)
			self:_apply(_parse(data))
		end)
end


function _apply(self, info)
	if info.enabled ~= "1" then
		return self:_disable()
	end
	self:_configureScreensaver()

	self.infoTime = tonumber(info.infoTime) or 20
	self.infoTimer:setInterval(self.infoTime * 1000)

	if not info.image then
		return
	end
	local key = info.image .. "|" .. (info.brightness or "") .. "|" .. (info.caption or "")
	if key == self.key then
		-- unchanged; set the wallpaper anyway in case something replaced it
		if self.plain and not self.infoShown then
			Framework:setBackground(self.plain)
		end
		return
	end

	self:_get(self.base .. info.image, function(data)
		local ok, err = pcall(self._render, self, data,
			tonumber(info.brightness) or 70, info.caption or "")
		if not ok then
			log:warn("Cannot render picture: ", tostring(err))
			return
		end
		self.key = key
		self.enabled = true
		if not self.infoShown then
			Framework:setBackground(self.plain)
		end
	end)
end


-- Surface to Tile via a BMP file that is deleted right away
function _toTile(srf)
	srf:saveBMP(TMP)
	local fh = io.open(TMP, "rb")
	local data = fh:read("*a")
	fh:close()
	os.remove(TMP)
	return Tile:loadImageData(data, #data)
end


function _render(self, data, brightness, caption)
	local img = Surface:loadImageData(data, #data)
	local iw, ih = img:getSize()
	local sw, sh = Framework:getScreenSize()

	-- crop centered (the server delivers a picture that covers the screen)
	local base = Surface:newRGB(sw, sh)
	base:filledRectangle(0, 0, sw, sh, 0x000000FF)
	local sx = math.max(0, math.floor((iw - sw) / 2))
	local sy = math.max(0, math.floor((ih - sh) / 2))
	local dx = math.max(0, math.floor((sw - iw) / 2))
	local dy = math.max(0, math.floor((sh - ih) / 2))
	img:blitClip(sx, sy, math.min(iw, sw), math.min(ih, sh), base, dx, dy)
	img:release()

	-- dim so the clock stays readable
	local alpha = math.floor((100 - brightness) * 255 / 100 + 0.5)
	if alpha > 0 then
		base:filledRectangle(0, 0, sw, sh, alpha)
	end
	local plain = _toTile(base)

	self:_drawCaption(base, caption, sw)
	local info = _toTile(base)
	base:release()

	self.plain, self.info = plain, info
end


function _wrap(font, text, width, maxLines)
	local lines, cur = {}, ""
	for word in string.gmatch(text, "%S+") do
		local test = (cur == "") and word or (cur .. " " .. word)
		if font:width(test) <= width then
			cur = test
		else
			if cur ~= "" then
				table.insert(lines, cur)
			end
			cur = word
		end
	end
	if cur ~= "" then
		table.insert(lines, cur)
	end
	if #lines > maxLines then
		local last = lines[maxLines]
		while last ~= "" and font:width(last .. " \226\128\166") > width do
			last = string.match(last, "^(.*) %S+$") or ""
		end
		for i = #lines, maxLines, -1 do
			table.remove(lines, i)
		end
		table.insert(lines, last .. " \226\128\166")
	end
	return lines
end


function _drawCaption(self, srf, text, sw)
	if not text or text == "" then
		return
	end
	local c = CAPTION[self.machine] or CAPTION.baby
	local font = Font:load(FONT, c.size)
	local lines = _wrap(font, text, sw - 16, c.lines)

	-- dark gradient behind the text, fading out downwards
	local bandH = c.top + #lines * c.line + 8
	for y = 0, bandH - 1 do
		local a = math.floor(170 * (1 - y / bandH) ^ 0.8)
		if a > 0 then
			srf:hline(0, sw - 1, y, a)
		end
	end

	local y = c.top
	for _, line in ipairs(lines) do
		local x = math.floor((sw - font:width(line)) / 2)
		local shadow = Surface:drawText(font, 0x000000C8, line)
		shadow:blit(srf, x + 1, y + 1)
		shadow:release()
		local txt = Surface:drawText(font, 0xE6E6E6FF, line)
		txt:blit(srf, x, y)
		txt:release()
		y = y + c.line
	end
end


-- Once: transparent clock as screensaver for "stopped" and "off".
-- The previous values are kept for _disable.
function _configureScreensaver(self)
	local s = self:getSettings()
	if s.ssConfigured then
		return
	end
	local ss = appletManager:loadApplet("ScreenSavers")
	if not ss then
		return
	end
	local st = ss:getSettings()
	s.savedWhenStopped, s.savedWhenOff = st.whenStopped, st.whenOff
	st.whenStopped, st.whenOff = CLOCK, CLOCK
	ss:storeSettings()
	s.ssConfigured = true
	self:storeSettings()
end


-- Deselected in the plugin: restore default wallpaper and previous screensaver
function _disable(self)
	self.key, self.plain, self.info = nil, nil, nil
	self.infoTimer:stop()
	self.infoShown = false
	if self.enabled ~= false then
		appletManager:callService("setBackground", nil, self.playerId)
	end
	self.enabled = false

	local s = self:getSettings()
	if s.ssConfigured then
		local ss = appletManager:loadApplet("ScreenSavers")
		if ss then
			local st = ss:getSettings()
			if st.whenStopped == CLOCK and s.savedWhenStopped then
				st.whenStopped = s.savedWhenStopped
			end
			if st.whenOff == CLOCK and s.savedWhenOff then
				st.whenOff = s.savedWhenOff
			end
			ss:storeSettings()
		end
		s.ssConfigured, s.savedWhenStopped, s.savedWhenOff = nil, nil, nil
		self:storeSettings()
	end
end


function _clockScreensaverActive(self)
	local ss = appletManager:getAppletInstance("ScreenSavers")
	if not (ss and ss:isScreensaverActive()) then
		return false
	end
	-- ss.current is nil while the device is off, so check the style of the
	-- top window instead (Clock, ClockTransparent, ClockBlack)
	local w = Framework.windowStack and Framework.windowStack[1]
	local style = w and w:getStyle()
	return style ~= nil and string.find(style, "^Clock") ~= nil
end


-- Shared logic for tap and knob. isTrigger: this event counts as a press
-- (Touch: MOUSE_PRESS; accompanying DOWN/UP/DRAG are only swallowed).
function _handle(self, isTrigger)
	if not self.info or self.infoShown or not self:_clockScreensaverActive() then
		-- second press (or no clock): carry on as usual, the clock closes
		if self.infoShown and isTrigger then
			self:hideInfo()
		end
		return EVENT_UNUSED
	end
	-- first press while the clock runs: show the caption, keep the clock
	if isTrigger then
		self:showInfo()
	end
	return EVENT_CONSUME
end


function _addTapListener(self)
	Framework:addListener(EVENT_MOUSE_DOWN | EVENT_MOUSE_UP | EVENT_MOUSE_PRESS
			| EVENT_MOUSE_HOLD | EVENT_MOUSE_DRAG,
		function(event)
			return self:_handle(event:getType() == EVENT_MOUSE_PRESS)
		end,
		-1)
end


-- Radio: knob press. We react to the key event (not the "go" action),
-- because while the device is off the clock drops all input except power
-- and no action is generated at all.
function _addKnobListener(self)
	Framework:addListener(EVENT_KEY_PRESS,
		function(event)
			if event:getKeycode() ~= KEY_GO then
				return EVENT_UNUSED
			end
			local hadInfo = self.info ~= nil
			local res = self:_handle(true)
			if res == EVENT_UNUSED and hadInfo and jiveMain:getSoftPowerState() == "off"
					and self:_clockScreensaverActive() then
				-- second press while off: switch on like the power button
				Framework:pushAction("power_on")
				return EVENT_CONSUME
			end
			return res
		end,
		-1)
end


function showInfo(self)
	if not self.info then
		return
	end
	self.infoShown = true
	Framework:setBackground(self.info)
	self.infoTimer:restart()
end


function hideInfo(self)
	self.infoTimer:stop()
	self.infoShown = false
	if self.plain then
		Framework:setBackground(self.plain)
	end
end


function free(self)
	-- resident: never unload
	return false
end
