--[[
Hooks into KOReader's paged reader modules. Every hook falls back on the original method
unless the dual page plugin is active, so single page reading is left untouched.

In dual mode the spread is treated as one big "page":
- view.page_area is the spread (in spread pixels, origin at its top left corner),
- view.visible_area is the window of it shown on screen, so KOReader's own panning applies,
- view.dual_layout holds the per page zooms, positions and crops (see DualPage:computeLayout).
--]]
local Event = require("ui/event")
local Geom = require("ui/geometry")
local ReaderHinting = require("apps/reader/modules/readerhinting")
local ReaderPaging = require("apps/reader/modules/readerpaging")
local ReaderThumbnail = require("apps/reader/modules/readerthumbnail")
local ReaderView = require("apps/reader/modules/readerview")
local ReaderZooming = require("apps/reader/modules/readerzooming")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local optionsutil = require("ui/data/optionsutil")

if ReaderView._dualpage_patched then
    return
end
ReaderView._dualpage_patched = true

local function activeDual(module)
    local dual = module.ui and module.ui.dualpage
    if dual and dual:isActive() then
        return dual
    end
end

local function dualLayout(view)
    if view.dual_layout and activeDual(view) then
        return view.dual_layout
    end
end

-- ReaderView

local orig_recalculate = ReaderView.recalculate
function ReaderView:recalculate()
    local dual = self.ui.paging and self.state.page and activeDual(self)
    if not dual then
        self.dual_layout = nil
        return orig_recalculate(self)
    end

    self.dialog.dithered = nil
    local avail_w, avail_h = dual:getAvailableSize()
    local layout = dual:computeLayout(self.state.page, avail_w, avail_h)
    self.dual_layout = layout
    self.page_area = Geom:new({ x = 0, y = 0, w = layout.w, h = layout.h })

    -- Start at the top, on the reading side; offsetWithin shrinks us to the spread if it's smaller.
    local va = self.visible_area
    va.w, va.h = avail_w, avail_h
    va.x = dual.rtl and math.max(0, layout.w - avail_w) or 0
    va.y = 0
    va:offsetWithin(self.page_area, 0, 0)
    self.dim_area:clear()
    self.ui:handleEvent(Event:new("ViewRecalculate", va, self.page_area))

    -- Center the spread in the available area.
    self.state.offset = Geom:new({
        x = math.floor((self.dimen.w - va.w) / 2),
        y = math.floor((avail_h - va.h) / 2),
    })

    self:setupNoteMarkPosition()
    UIManager:setDirty(self.dialog, self.currently_scrolling and "fast" or "partial")
end

local orig_drawSinglePage = ReaderView.drawSinglePage
function ReaderView:drawSinglePage(bb, x, y)
    local layout = dualLayout(self)
    if not layout then
        return orig_drawSinglePage(self, bb, x, y)
    end
    local va = self.visible_area
    for __, p in ipairs(layout.pages) do
        local shown = Geom:new({ x = p.x, y = 0, w = p.w, h = p.h }):intersect(va)
        if shown.w > 0 and shown.h > 0 then
            local rect = Geom:new({
                x = p.crop_x + shown.x - p.x,
                y = p.crop_y + shown.y,
                w = shown.w,
                h = shown.h,
            })
            self.document:drawPage(
                bb,
                x + self.state.offset.x + shown.x - va.x,
                y + self.state.offset.y + shown.y - va.y,
                rect,
                p.page,
                p.zoom,
                self.state.rotation,
                self.state.gamma,
                self.state.saturation
            )
        end
    end
    UIManager:nextTick(self.emitHintPageEvent)
end

-- Screen position -> page position (taps, links, highlights)
local orig_getSinglePagePosition = ReaderView.getSinglePagePosition
function ReaderView:getSinglePagePosition(pos)
    local layout = dualLayout(self)
    if not layout then
        return orig_getSinglePagePosition(self, pos)
    end
    local sx = pos.x - self.state.offset.x + self.visible_area.x
    local sy = pos.y - self.state.offset.y + self.visible_area.y
    local target = layout.pages[1]
    for __, p in ipairs(layout.pages) do
        if sx >= p.x then
            target = p
        end
    end
    return {
        x = (sx - target.x + target.crop_x) / target.zoom,
        y = (sy + target.crop_y) / target.zoom,
        page = target.page,
        zoom = target.zoom,
        rotation = self.state.rotation,
    }
end

local function findPage(layout, page)
    for __, p in ipairs(layout.pages) do
        if p.page == page then
            return p
        end
    end
end

-- Page rectangle -> screen rectangle (highlights, link boxes)
local orig_pageToScreenTransform = ReaderView.pageToScreenTransform
function ReaderView:pageToScreenTransform(page, rect)
    local layout = dualLayout(self)
    if not layout then
        return orig_pageToScreenTransform(self, page, rect)
    end
    local p = findPage(layout, page)
    if not p then
        return
    end
    local trans = Geom:new(rect):copy()
    trans:transformByScale(p.zoom, p.zoom)
    trans.x = trans.x - p.crop_x + p.x
    trans.y = trans.y - p.crop_y
    if self.visible_area:intersectWith(trans) then
        return Geom:new({
            x = self.state.offset.x + trans.x - self.visible_area.x,
            y = self.state.offset.y + trans.y - self.visible_area.y,
            w = trans.w,
            h = trans.h,
        })
    end
end

local orig_getScreenPageArea = ReaderView.getScreenPageArea
function ReaderView:getScreenPageArea(page)
    local layout = dualLayout(self)
    local p = layout and findPage(layout, page)
    if not p then
        return orig_getScreenPageArea(self, page)
    end
    local shown = Geom:new({ x = p.x, y = 0, w = p.w, h = p.h }):intersect(self.visible_area)
    return Geom:new({
        x = self.state.offset.x + shown.x - self.visible_area.x,
        y = self.state.offset.y + shown.y - self.visible_area.y,
        w = math.max(0, shown.w),
        h = math.max(0, shown.h),
    })
end

-- Going back from a link restores the previous view geometry (ReaderPaging:onRestoreBookLocation).
-- If it was saved in single mode or with another zoom, it doesn't fit the spread: lay it out again.
local orig_restoreViewContext = ReaderView.restoreViewContext
function ReaderView:restoreViewContext(ctx)
    local restored = orig_restoreViewContext(self, ctx)
    local layout = restored and dualLayout(self)
    if layout and (self.page_area.w ~= layout.w or self.page_area.h ~= layout.h) then
        self:recalculate()
    end
    return restored
end

local orig_getCurrentPageList = ReaderView.getCurrentPageList
function ReaderView:getCurrentPageList()
    local layout = dualLayout(self)
    if not layout then
        return orig_getCurrentPageList(self)
    end
    local pages = {}
    for i, page in ipairs(layout.pair) do
        pages[i] = page
    end
    return pages
end

-- ReaderPaging

local orig_onGotoPageRel = ReaderPaging.onGotoPageRel
function ReaderPaging:onGotoPageRel(diff, no_page_turn)
    local dual = activeDual(self)
    local view = self.view
    local layout = dual and view.dual_layout
    if not layout then
        return orig_onGotoPageRel(self, diff, no_page_turn)
    end

    local va, pa = view.visible_area, view.page_area
    local zooming = self.ui.zooming
    local h_step = math.max(1, math.floor(va.w * (1 - zooming.zoom_overlap_h / 100)))
    local v_step = math.max(1, math.floor(va.h * (1 - zooming.zoom_overlap_v / 100)))
    local max_x, max_y = math.max(0, pa.w - va.w), math.max(0, pa.h - va.h)
    local line_start = dual.rtl and max_x or 0
    local line_end = dual.rtl and 0 or max_x
    local forward = diff > 0
    local rightward = forward ~= dual.rtl

    -- Pan through a spread bigger than the screen: along the line first, then down/up.
    local dx, dy = 0, 0
    if rightward and va.x < max_x then
        dx = math.min(h_step, max_x - va.x)
    elseif not rightward and va.x > 0 then
        dx = -math.min(h_step, va.x)
    elseif forward and va.y < max_y then
        dy = math.min(v_step, max_y - va.y)
        dx = line_start - va.x
    elseif not forward and va.y > 0 then
        dy = -math.min(v_step, va.y)
        dx = line_end - va.x
    end
    if dx ~= 0 or dy ~= 0 then
        view:PanningUpdate(dx, dy)
        view.footer:onUpdateFooter(view.footer_visible)
        return true
    end

    if no_page_turn then
        return
    end

    local target
    if diff == 1 then
        target = layout.pair[#layout.pair] + 1
    elseif diff == -1 then
        -- First page of the previous pair, so the page number keeps stepping by pairs.
        target = layout.pair[1] > 1 and dual:getPair(layout.pair[1] - 1)[1] or 0
    else
        target = self.current_page + diff
    end
    if target > self.number_of_pages then
        self.ui:handleEvent(Event:new("EndOfBook"))
        return true
    end
    if target < 1 then
        return true
    end
    self:_gotoPage(target)
    view.dim_area:clear()
    if not forward then
        -- Going back: land on the end of the previous spread.
        va, pa = view.visible_area, view.page_area
        local end_x = dual.rtl and 0 or math.max(0, pa.w - va.w)
        view:PanningUpdate(end_x - va.x, math.max(0, pa.h - va.h) - va.y)
    end
    return true
end

-- Keep the current page on the first page of its pair, so the page number steps evenly.
-- Only once our settings are read: until then we don't know whether the first page is a cover.
local orig_gotoPage = ReaderPaging._gotoPage
function ReaderPaging:_gotoPage(number, orig_mode)
    local dual = number and activeDual(self)
    if dual and dual.settings_read then
        number = dual:getPair(number)[1]
    end
    return orig_gotoPage(self, number, orig_mode)
end

-- In-page positions (from links, ToC...) assume single page zoom: just go to the page.
local orig_onGotoPage = ReaderPaging.onGotoPage
function ReaderPaging:onGotoPage(number, pos)
    if pos and activeDual(self) then
        pos = nil
    end
    return orig_onGotoPage(self, number, pos)
end

-- ReaderZooming: pinch/free zoom only make sense for a single page.

for __, name in ipairs({ "onSpread", "onPinch", "onToggleFreeZoom" }) do
    local orig = ReaderZooming[name]
    ReaderZooming[name] = function(self, ...)
        if activeDual(self) then
            return
        end
        return orig(self, ...)
    end
end

-- ReaderHinting: pre-render the next spread with its own zooms.

local orig_onHintPage = ReaderHinting.onHintPage
function ReaderHinting:onHintPage()
    local dual = activeDual(self)
    local layout = dual and self.view.dual_layout
    if not layout or not self.view.hinting then
        return orig_onHintPage(self)
    end
    local next_page = layout.pair[#layout.pair] + 1
    if next_page <= self.document.info.number_of_pages then
        local avail_w, avail_h = dual:getAvailableSize()
        for __, p in ipairs(dual:computeLayout(next_page, avail_w, avail_h).pages) do
            self.document:hintPage(p.page, p.zoom, self.view.state.rotation, self.view.state.gamma, self.view.state.saturation)
        end
    end
    return true
end

-- ReaderThumbnail: page browser / book map thumbnails are single pages.
-- This runs in a subprocess, so the flag never leaks into the reader.

local orig_getPageImage = ReaderThumbnail._getPageImage
function ReaderThumbnail:_getPageImage(page)
    if self.ui.dualpage then
        self.ui.dualpage.suspended = true
    end
    return orig_getPageImage(self, page)
end

-- Bottom menu: "Page Mode: single / dual" in the page view tab.

local KoptOptions = require("ui/data/koptoptions")
for __, tab in ipairs(KoptOptions) do
    if tab.icon == "appbar.pageview" then
        local exists = false
        for __, opt in ipairs(tab.options) do
            if opt.name == "page_mode" then
                exists = true
            end
        end
        if not exists then
            table.insert(tab.options, 2, {
                name = "page_mode",
                name_text = _("Page Mode"),
                toggle = { _("single"), _("dual"), _("dual cover") },
                values = { 1, 2, 3 },
                default_value = 2,
                event = "SetPageMode",
                args = { 1, 2, 3 },
                enabled_func = function(configurable)
                    return optionsutil.enableIfEquals(configurable, "text_wrap", 0)
                end,
                name_text_hold_callback = optionsutil.showValues,
                help_text = _([[- 'single' shows one page at a time.
- 'dual' shows two pages side by side when the device is in landscape.
- 'dual cover' shows the first page alone and centered, then pairs pages 2-3, 4-5...

In dual mode, Zoom to (page / content) and Fit (full / width / height) apply to the whole spread, and Page Crop works on both pages.]]),
            })
        end
        break
    end
end

-- Main menu: put "Dual page mode" next to the zoom settings.

local order = require("ui/elements/reader_menu_order")
if order.typeset then
    local present, pos = false, nil
    for i, item in ipairs(order.typeset) do
        if item == "dual_page" then
            present = true
        elseif item == "switch_zoom_mode" then
            pos = i + 1
        end
    end
    if not present then
        table.insert(order.typeset, pos or #order.typeset + 1, "dual_page")
    end
end
