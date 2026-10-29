--[[
Dual page: show two pages of a PDF/CBZ/DjVu side by side when the device is in landscape.

The spread layout honours KOReader's own bottom-menu settings:
- "Zoom to: page" uses the full pages, "Zoom to: content" (and columns/rows/manual) uses the
  page crop boxes (auto / semi-auto / manual Page Crop), so blank margins are cut off.
- "Fit: full / width / height" fits the whole spread to the screen, its width or its height.
  When the spread is bigger than the screen, page turns pan through it before moving on.
--]]
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local Notification = require("ui/widget/notification")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")
local Screen = Device.screen

require("dualpage_patches")

local DualPage = WidgetContainer:extend({
    name = "dualpage",
    is_doc_only = true,
    -- per document; nil means "use the global default"
    doc_enabled = nil,
    cover = false,
    rtl = false,
    -- set in thumbnail subprocesses so page previews stay single pages
    suspended = false,
    settings_read = false,
})

function DualPage:init()
    self:onDispatcherRegisterActions()
    if self.ui.paging then
        self.ui.menu:registerToMainMenu(self)
    end
end

function DualPage:onDispatcherRegisterActions()
    Dispatcher:registerAction("dualpage_toggle", {
        category = "none",
        event = "ToggleDualPageMode",
        title = _("Toggle dual page mode"),
        paging = true,
    })
    Dispatcher:registerAction("dualpage_toggle_cover", {
        category = "none",
        event = "ToggleDualPageCover",
        title = _("Toggle dual page: first page is cover"),
        paging = true,
    })
    Dispatcher:registerAction("dualpage_toggle_rtl", {
        category = "none",
        event = "ToggleDualPageRTL",
        title = _("Toggle dual page: right to left"),
        paging = true,
    })
end

function DualPage:onReadSettings(config)
    -- Fall back on the cover/RTL settings of the old ComicReader plugin, if any. Its on/off flag
    -- isn't migrated: it was saved in every book and turned off whenever the device was in portrait.
    local legacy = config:readSetting("paging") or {}
    self.doc_enabled = config:readSetting("dualpage_enabled")
    local cover, rtl = config:readSetting("dualpage_cover"), config:readSetting("dualpage_rtl")
    if cover == nil then
        cover = legacy.dual_page_mode_first_page_is_cover
    end
    if rtl == nil then
        rtl = legacy.dual_page_mode_rtl
    end
    self.cover = cover and true or false
    self.rtl = rtl and true or false
    self.settings_read = true
    self:syncConfigurable()
end

function DualPage:onSaveSettings()
    if not self.ui.paging then
        return
    end
    self.ui.doc_settings:saveSetting("dualpage_enabled", self.doc_enabled)
    self.ui.doc_settings:saveSetting("dualpage_cover", self.cover)
    self.ui.doc_settings:saveSetting("dualpage_rtl", self.rtl)
end

function DualPage:onReaderReady()
    -- The first page was laid out before our settings were read.
    if self.ui.paging then
        self:snapToPairStart()
        self.ui.view:recalculate()
    end
end

-- Rotating to landscape may turn dual mode on.
function DualPage:onSetDimensions()
    self:snapToPairStart()
end

-- Move the current page to the first page of its pair (e.g. when opened on a right hand page).
function DualPage:snapToPairStart()
    local paging = self.ui.paging
    if paging and paging.current_page > 0 and self:isActive() then
        paging:_gotoPage(paging.current_page)
    end
end

function DualPage:isEnabled()
    if self.doc_enabled ~= nil then
        return self.doc_enabled
    end
    return G_reader_settings:nilOrTrue("dualpage_default")
end

-- Whether spreads are currently being shown.
function DualPage:isActive()
    local ui = self.ui
    if self.suspended or not ui.paging or not ui.document or ui.view.page_scroll then
        return false
    end
    if ui.document.configurable.text_wrap == 1 then
        return false
    end
    return Screen:getScreenMode() == "landscape" and self:isEnabled()
end

function DualPage:syncConfigurable()
    if self.ui.paging and self.ui.document then
        local mode = 1
        if self:isEnabled() then
            mode = self.cover and 3 or 2
        end
        self.ui.document.configurable.page_mode = mode
    end
end

function DualPage:refresh()
    self:snapToPairStart()
    self.ui:handleEvent(Event:new("RedrawCurrentPage"))
end

function DualPage:setEnabled(enabled)
    self.doc_enabled = enabled
    if enabled and self.ui.view.page_scroll then
        -- Spreads need page view.
        self.ui:handleEvent(Event:new("SetScrollMode", false))
    end
    self:syncConfigurable()
    if enabled and Screen:getScreenMode() ~= "landscape" then
        Notification:notify(_("Dual page mode will be used in landscape."))
    end
    self:refresh()
end

-- From the bottom menu toggle: 1 = single, 2 = dual, 3 = dual with the first page alone (cover)
function DualPage:onSetPageMode(mode)
    if not self.ui.paging then
        return
    end
    if mode == 2 or mode == 3 then
        self.cover = mode == 3
    end
    self:setEnabled(mode == 2 or mode == 3)
    return true
end

function DualPage:onToggleDualPageMode()
    if not self.ui.paging then
        return
    end
    self:setEnabled(not self:isEnabled())
    Notification:notify(self:isEnabled() and _("Dual page mode enabled.") or _("Dual page mode disabled."))
    return true
end

function DualPage:onToggleDualPageCover()
    self.cover = not self.cover
    self:syncConfigurable()
    self:refresh()
    return true
end

function DualPage:onToggleDualPageRTL()
    self.rtl = not self.rtl
    self:refresh()
    return true
end

-- Pages shown together with the given page, in reading order.
function DualPage:getPair(page)
    local n = self.ui.paging.number_of_pages
    if not n or n < 1 then
        n = self.ui.document:getPageCount()
    end
    page = math.max(1, math.min(page or 1, n))
    local base
    if self.cover then
        if page == 1 then
            return { 1 }
        end
        base = (page % 2 == 0) and page or page - 1
    else
        base = (page % 2 == 1) and page or page - 1
    end
    if base + 1 <= n then
        return { base, base + 1 }
    end
    return { base }
end

-- Screen space available to the spread (the footer may take some of it).
function DualPage:getAvailableSize()
    local view = self.ui.view
    local w, h = view.dimen.w, view.dimen.h
    if view.footer_visible and not view.footer.settings.reclaim_height then
        h = h - view.footer:getHeight()
    end
    return w, h
end

--[[
Lay out the spread containing `page`.

Both pages are scaled to the same height so they line up. When cropping, each page keeps its
own horizontal crop, while the vertical crop is the union of both pages' crops so that lines
stay aligned across the spread.

Returns { pair = {...}, w, h, pages = { {page, zoom, x, w, h, crop_x, crop_y}, ... } } where
pages are in left-to-right screen order, x/w/h are in spread pixels, and crop_x/crop_y are
the offsets of the shown area inside the zoomed page.
--]]
function DualPage:computeLayout(page, avail_w, avail_h)
    local doc = self.ui.document
    local zooming = self.ui.zooming
    local zoom_mode = zooming.zoom_mode or "page"

    local genus, fit = zoom_mode:match("^(page)(%l*)$")
    if not genus then
        genus, fit = zoom_mode:match("^(content)(%l*)$")
    end
    if zoom_mode == "free" then
        genus, fit = "page", ""
    elseif not genus then
        -- columns, rows, manual: zoom factor applied to a width fit
        genus, fit = zoom_mode, "manual"
    end
    -- Same rule as ReaderZooming:getZoom(): crop unless zooming to page, or page crop is "none".
    local crop = genus ~= "page" and doc.configurable.trim_page ~= 3

    local pair = self:getPair(page)
    local boxes = {}
    local t0, t1 = 1, 0
    for i, p in ipairs(pair) do
        local native = doc:getNativePageDimensions(p)
        local box = { x = 0, y = 0, w = native.w, h = native.h }
        if crop then
            local ub = doc:getUsedBBoxDimensions(p, 1)
            -- Like ReaderZooming, ignore a bbox larger than the page (koreader/koreader#970).
            if ub.w > 0 and ub.h > 0 and ub.w <= native.w and ub.h <= native.h then
                box = { x = ub.x or 0, y = ub.y or 0, w = ub.w, h = ub.h }
            end
        end
        boxes[i] = { page = p, native = native, box = box }
        t0 = math.min(t0, box.y / native.h)
        t1 = math.max(t1, (box.y + box.h) / native.h)
    end

    for __, b in ipairs(boxes) do
        b.crop_h = (t1 - t0) * b.native.h
    end
    if crop and #boxes == 2 then
        self:equalizeCropWidths(boxes)
    end

    -- Spread width when its height is 1
    local unit_w = 0
    for __, b in ipairs(boxes) do
        unit_w = unit_w + b.box.w / b.crop_h
    end
    -- A lone page (cover, last page) keeps the size it would have next to a neighbour.
    local fit_w = #boxes == 1 and unit_w * 2 or unit_w

    local s -- spread height
    if fit == "width" then
        s = avail_w / fit_w
    elseif fit == "height" then
        s = avail_h
    elseif fit == "manual" then
        local factor = self.ui.doc_settings:readSetting("kopt_zoom_factor")
            or G_reader_settings:readSetting("kopt_zoom_factor")
            or zooming.kopt_zoom_factor
        s = avail_w / fit_w * factor
    else
        s = math.min(avail_h, avail_w / fit_w)
    end

    local h = math.floor(s)
    local pages = {}
    for i, b in ipairs(boxes) do
        local zoom = s / b.crop_h
        pages[i] = {
            page = b.page,
            zoom = zoom,
            w = math.floor(b.box.w * zoom),
            h = h,
            crop_x = math.floor(b.box.x * zoom),
            crop_y = math.floor(t0 * b.native.h * zoom),
        }
    end
    if self.rtl and #pages == 2 then
        pages[1], pages[2] = pages[2], pages[1]
    end
    local x = 0
    for __, p in ipairs(pages) do
        p.x = x
        x = x + p.w
    end

    return { pair = pair, pages = pages, w = x, h = h }
end

--[[
Give both cropped pages the same width on screen, so the gutter is centered and the outer
edges match, even when only one page has margin notes. The narrower crop is widened on its
outer side (left side of the left page, right side of the right page), keeping the text
blocks against the gutter. If the page edge is reached, the rest is taken on the inner side.
--]]
function DualPage:equalizeCropWidths(boxes)
    -- Widths are compared at the shared display height, i.e. relative to crop_h.
    local target = math.max(boxes[1].box.w / boxes[1].crop_h, boxes[2].box.w / boxes[2].crop_h)
    for i, b in ipairs(boxes) do
        local box, page_w = b.box, b.native.w
        local extra = math.min(target * b.crop_h, page_w) - box.w
        if extra > 0 then
            -- First page in reading order is on the left, unless right to left.
            local on_left = (i == 1) ~= self.rtl
            local x0, x1 = box.x, box.x + box.w
            if on_left then
                x0 = x0 - extra
                if x0 < 0 then
                    x1, x0 = x1 - x0, 0
                end
            else
                x1 = x1 + extra
                if x1 > page_w then
                    x0, x1 = x0 - (x1 - page_w), page_w
                end
            end
            box.x, box.w = math.max(0, x0), math.min(page_w, x1) - math.max(0, x0)
        end
    end
end

function DualPage:addToMainMenu(menu_items)
    menu_items.dual_page = {
        text = _("Dual page mode"),
        sub_item_table = {
            {
                text = _("Show two pages in landscape"),
                checked_func = function()
                    return self:isEnabled()
                end,
                callback = function()
                    self:setEnabled(not self:isEnabled())
                end,
                help_text = _([[Show two pages side by side when the device is in landscape (this book).

Use the bottom menu to adjust the spread:
- Zoom to: page shows full pages, Zoom to: content uses Page Crop (auto, semi-auto or manual) to cut blank margins.
- Fit: full / width / height fits the spread to the screen, its width or its height. Page turns pan through a spread that doesn't fit.]]),
            },
            {
                text = _("First page is cover"),
                checked_func = function()
                    return self.cover
                end,
                callback = function()
                    self:onToggleDualPageCover()
                end,
            },
            {
                text = _("Right to left (manga)"),
                checked_func = function()
                    return self.rtl
                end,
                callback = function()
                    self:onToggleDualPageRTL()
                end,
                separator = true,
            },
            {
                text = _("Enable by default for new books"),
                checked_func = function()
                    return G_reader_settings:nilOrTrue("dualpage_default")
                end,
                callback = function()
                    G_reader_settings:flipNilOrTrue("dualpage_default")
                end,
            },
        },
    }
end

return DualPage
