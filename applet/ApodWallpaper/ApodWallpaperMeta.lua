--[[
ApodWallpaper: NASA picture of the day as clock wallpaper.
Belongs to the Lyrion plugin "ApodWallpaper", which provides picture and
settings. The applet is resident (loaded at startup and kept active).
]]

local oo            = require("loop.simple")
local AppletMeta    = require("jive.AppletMeta")

local appletManager = appletManager

module(...)
oo.class(_M, AppletMeta)


function jiveVersion(meta)
	return 1, 1
end


function defaultSettings(meta)
	return {}
end


function registerApplet(meta)
end


function configureApplet(meta)
	appletManager:loadApplet("ApodWallpaper")
end
