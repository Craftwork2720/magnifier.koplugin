-- The magnifier inside KOReader's image viewer: samples the displayed image.

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Geom = require("ui/geometry")
local ImageViewer = require("ui/widget/imageviewer")
local RenderImage = require("ui/renderimage")
local UIManager = require("ui/uimanager")
local Engine = require("magnifier_engine")
local Zoom = require("magnifier_zoom")

local Screen = Device.screen

local MagnifierImageViewer = {}

local function clamp(v, lo, hi)
    return v < lo and lo or (v > hi and hi or v)
end

local function enabled()
    return G_reader_settings == nil
        or G_reader_settings:nilOrTrue("magnifier_enabled")
end

local function freeTile(st)
    if st.tile then
        st.tile:free()
        st.tile = nil
    end
end

local function hide(viewer)
    local st = viewer._magnifier_iv
    if not (st and st.showing) then
        return
    end
    st.showing = false
    UIManager:setDirty(viewer, "ui", st.region)
    st.region = nil
end

-- The pixels to sample and their screen scale, native when it is reachable.
local function sourceFor(viewer)
    local wg = viewer._image_wg
    local bb = wg and wg._bb
    if not (bb and wg.dimen) then
        return nil
    end
    local native = viewer.image
    local rotated = wg.rotation_angle and wg.rotation_angle ~= 0
    if not rotated and type(native) == "cdata"
            and type(native.getWidth) == "function"
            and native:getWidth() > 0 then
        local ds = bb:getWidth() / native:getWidth()
        if ds > 0 then
            return native, ds
        end
    end
    return bb, 1
end

local function buildTile(viewer, pos, level)
    local source, ds = sourceFor(viewer)
    if not source then
        return nil
    end
    local wg = viewer._image_wg
    local bb = wg._bb
    local fx = wg._offset_x + (pos.x - wg.dimen.x)
    local fy = wg._offset_y + (pos.y - wg.dimen.y)
    if fx < 0 or fy < 0
            or fx >= bb:getWidth() or fy >= bb:getHeight() then
        return nil
    end
    local want_w, want_h, border = Engine.bubbleSpan(pos)
    local scale = ds * level
    local src_w, src_h, out_w, out_h = Engine.fitBubble(want_w, want_h,
        scale, source:getWidth(), source:getHeight())
    if not src_w then
        return nil
    end
    -- The finger is in display pixels; the source point sits at 1/ds of that.
    local sx = clamp(math.floor(fx / ds - src_w / 2 + 0.5), 0,
        source:getWidth() - src_w)
    local sy = clamp(math.floor(fy / ds - src_h / 2 + 0.5), 0,
        source:getHeight() - src_h)
    local crop = Blitbuffer.new(src_w, src_h, source:getType())
    crop:blitFrom(source, 0, 0, sx, sy, src_w, src_h)
    local tile = crop
    if out_w ~= src_w or out_h ~= src_h then
        local ok, scaled = pcall(RenderImage.scaleBlitBuffer, RenderImage,
            crop, out_w, out_h, false)
        if not (ok and scaled) then
            crop:free()
            return nil
        end
        if scaled ~= crop then
            crop:free()
        end
        tile = scaled
    end
    return tile, border
end

local function show(viewer, pos)
    local level = Zoom.current()
    local tile, border = buildTile(viewer, pos, level)
    if not tile then
        return false
    end
    hide(viewer)
    local st = viewer._magnifier_iv
    if not st then
        st = {}
        viewer._magnifier_iv = st
    end
    freeTile(st)
    local ow = tile:getWidth() + 2 * border
    local oh = tile:getHeight() + 2 * border
    local bx, by = Engine.placeBubble(pos, ow, oh)
    st.tile = tile
    st.box = { x = bx, y = by, w = ow, h = oh, border = border }
    st.region = Geom:new{ x = bx, y = by, w = ow, h = oh }
    st.showing = true
    UIManager:setDirty(viewer, "ui", st.region)
    return true
end

local function attach(viewer)
    if viewer._magnifier_iv_hooked or type(viewer.onHold) ~= "function" then
        return
    end
    viewer._magnifier_iv_hooked = true
    local orig_hold = viewer.onHold
    viewer.onHold = function(this, arg, ges)
        if enabled() and ges and ges.pos and show(this, ges.pos) then
            this._magnifier_iv_owned = true
            return true
        end
        return orig_hold(this, arg, ges)
    end
    local orig_release = viewer.onHoldRelease
    viewer.onHoldRelease = function(this, arg, ges)
        if this._magnifier_iv_owned then
            this._magnifier_iv_owned = nil
            hide(this)
            local st = this._magnifier_iv
            if st then
                freeTile(st)
            end
            return true
        end
        return orig_release(this, arg, ges)
    end
    local orig_paint = viewer.paintTo
    viewer.paintTo = function(this, bb, x, y)
        orig_paint(this, bb, x, y)
        local st = this._magnifier_iv
        if st and st.showing and st.tile and st.box then
            local night = Screen.night_mode == true
            Engine.paintTile(bb, x, y, st.tile, st.box, false,
                Screen.sw_dithering,
                night and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK)
        end
    end
    local orig_close = viewer.onCloseWidget
    viewer.onCloseWidget = function(this, ...)
        local st = this._magnifier_iv
        if st then
            hide(this)
            freeTile(st)
            this._magnifier_iv = nil
            this._magnifier_iv_owned = nil
        end
        if type(orig_close) == "function" then
            return orig_close(this, ...)
        end
    end
end

function MagnifierImageViewer.install()
    if ImageViewer._magnifier_iv_patched then
        return
    end
    ImageViewer._magnifier_iv_patched = true
    local orig_init = ImageViewer.init
    function ImageViewer:init(...)
        orig_init(self, ...)
        -- Panels+ keeps the hold in its viewer for OCR text selection.
        if self.name ~= "panels_plus_panel_viewer" then
            attach(self)
        end
    end
end

return MagnifierImageViewer
