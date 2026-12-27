local PdfDocument = require("document/pdfdocument")
local Document = require("document/document")
local Image = require("km_image")
local D = PdfDocument:extend{
    provider = "komikku", provider_name = "Komga 漫画", is_pdf = false, is_komikku = true,
}

-- Fixed-layout manga must not enter PDF reflow or full-resolution KOpt filters.
D.getPageDimensions = Document.getPageDimensions
D.renderPage = Document.renderPage
function D:drawPage(...)
    local mode=require("km_app").config.comic_dither or "fs"
    if not self:qualityEnabled() or mode=="system" or not require("km_quality").canFinish then
        return Document.drawPage(self,...)
    end
    -- Only override the software blit for this call, including on errors.
    local saved=self.sw_dithering
    self.sw_dithering=mode=="bayer"
    local ok,err=pcall(Document.drawPage,self,...)
    self.sw_dithering=saved
    if not ok then error(err) end
end

function D:init()
    local App = require("km_app")
    App:init()
    local bytes = assert(require("km_files").read(self.file), "章节清单不存在")
    local m = require("json").decode(bytes)
    local dir = self.file:match("^(.*)/[^/]+$")
    assert(dir == App.cache:directory(m.address), "章节清单不属于当前 Komga 配置")
    self.km_manifest, self.km_dir = m, dir
    self.koptinterface = require("document/koptinterface")
    self.koptinterface:setDefaultConfigurable(self.configurable)
    self.is_reflowable, self.is_writable = false, false
    self.reflowable_font_size = 22
    self.render_mode = 0
    local owner, color = self, false
    self._document = {
        getPages = function() return #m.pages end,
        getToc = function() return {} end,
        getMetadata = function() return { title = m.title or "Komga" } end,
        setColorRendering = function(_, value) color = value end,
        getCacheSize = function() return 0 end,
        cleanCache = function() end,
        close = function()
            if owner.km_ahead then require("km_ahead").stop(owner) end
            Image.clear(owner)
        end,
        openPage = function(_, number)
            assert(number >= 1 and number <= #m.pages, "页码越界")
            local pdf = require("ffi/mupdf")
            local ok = App.cache:hasPage(dir, number)
            local path = ok and App.cache:pagePath(dir, number)
            local image
            if ok then
                local opened, result = pcall(function()
                    return pdf.openDocument(Image.prepare(owner,path,number,App.config.comic_original and owner.km_standard~=number))
                end)
                if opened and result then
                    image = result
                else
                    Image.clear(owner)
                    Image.log("open failed",number)
                    owner.km_bad_page = number
                    ok = false
                end
            end
            local page
            if ok then
                local opened, result = pcall(function()
                    image:setColorRendering(color)
                    return assert(image:openPage(1))
                end)
                if opened then
                    page = result
                else
                    image:close()
                    Image.clear(owner)
                    Image.log("page failed",number)
                    owner.km_bad_page = number
                    ok = false
                end
            end
            if not ok then
                if owner.km_worker then error("Preview unavailable") end
                if owner.km_bad_page==number and owner.km_failure then owner.km_failure(number) end
                local status = owner.km_page_status and owner.km_page_status[number]
                local title = owner.km_bad_page == number and "Image unavailable. Try standard quality." or status == "cancelled" and "Download cancelled" or (status == "failed" and "Page unavailable" or "Loading page...")
                image = pdf.openDocumentFromText("<html><body><h2>" .. title .. "</h2><p>Wait for the progress dialog, or turn to another page. Retry this chapter from the contents menu.</p></body></html>", "text/html")
                image:layoutDocument(758, 1024, 22)
                image:setColorRendering(color)
                page = image:openPage(1)
            end
            local closed = false
            local pixels = owner.km_pixels
            -- Keep the single-image document alive until its native page has been released.
            return setmetatable({ close = function()
                if closed then return end
                closed = true
                pcall(page.close,page)
                image:close()
            end, draw = function(_, dc, bb, ...)
                local quality = ok and owner.km_standard~=number and owner:qualityEnabled()
                local x,y = ...
                if quality then
                    local success,done = pcall(function()
                        return require("km_quality").draw(page,dc,bb,x,y,pixels,App.config)
                    end)
                    if success and done then
                        require("km_quality").finish(bb,App.config)
                        return
                    end
                    if not success then Image.log("quality fallback",number) end
                end
                local drawn, result = pcall(page.draw,page,dc,bb,...)
                if not drawn then
                    if owner.km_worker then error("Preview draw failed") end
                    owner.km_bad_page = number
                    Image.log("render failed",number)
                    bb:fill(require("ffi/blitbuffer").COLOR_WHITE)
                    if owner.km_failure then owner.km_failure(number) end
                    return
                end
                if ok and (number % 10 == 1 or App.config.comic_original) then Image.log("draw",number) end
                -- Transform fresh image pixels before caching, never a reused tile or the screen UI.
                if quality then
                    if x==0 and y==0 then
                        local w,h=page:getSize(dc)
                        if math.abs(w-bb.w)<2 and math.abs(h-bb.h)<2 then
                            require("km_quality").adjust(bb,App.config)
                            require("km_quality").finish(bb,App.config)
                        end
                    end
                end
                return result
            end }, { __index = function(_, k)
                local value = page[k]
                if type(value) == "function" then return function(_, ...) return value(page, ...) end end
                return value
            end })
        end,
    }
    self:updateColorRendering()
    self.is_open = true
    self.info.has_pages, self.info.configurable = true, true
    self:_readMetadata()
    self.mod_time = tostring(self.mod_time or 0) .. ":" .. tostring(require("socket").gettime())
end

function D:qualityEnabled()
    return require("km_app").config.comic_quality ~= false and not require("device").screen.night_mode
end

function D:invalidatePage(page)
    if self.km_ahead then require("km_ahead").stop(self) end
    self.km_versions = self.km_versions or {}
    self.km_versions[page] = (self.km_versions[page] or 0)+1
    if self.km_sizes then self.km_sizes[page] = nil end
    if self.km_bad_page == page then self.km_bad_page=nil end
    Image.clear(self)
end

function D:pageKey(page)
    if page and self.km_standard==page then return "|standard:"..tostring((self.km_versions or {})[page]) end
    local revision = self.km_versions and self.km_versions[page]
    local c=require("km_app").config
    return (require("km_app").config.comic_original and "|original" or "")
        .. (self:qualityEnabled() and ("|voyage2:"..tostring(c.comic_trim~=false)..":"..tostring(c.comic_gamma or 1)
            ..":"..tostring(c.comic_sharp or 2)..":"..(c.comic_dither or "fs")) or "")
        .. (revision and "|v"..revision or "")
end

-- KOReader's pgdim key is document-wide. Keep only dimensions for the current quality.
function D:getNativePageDimensions(page)
    if page==1 and not self.km_worker then require("km_ahead").adopt(self) end
    if self.km_ahead and self.km_ahead.pid and self.km_ahead.n==page then
        require("km_ahead").take(self)
    end
    self.km_sizes = self.km_sizes or {}
    if not self.km_sizes[page] then
        local box = self:getUsedBBox(page)
        self.km_sizes[page] = require("ui/geometry"):new{w=box.x1,h=box.y1}
    end
    return self.km_sizes[page]
end

function D:getPageBBox(page)
    -- Respect manual boxes without invoking KOpt's full-page rasterization.
    return Document.getPageBBox(self,page)
end

function D:getFullPageHash(...)
    return Document.getFullPageHash(self, ...) .. self:pageKey(...)
end

function D:getPagePartHash(...)
    return Document.getPagePartHash(self, ...) .. self:pageKey(...)
end

function D:getUsedBBox(pageno)
    local size=self.km_sizes and self.km_sizes[pageno]
    if size then return {x0=0,y0=0,x1=size.w,y1=size.h} end
    local page = self._document:openPage(pageno)
    local ok,w,h = pcall(page.getSize,page,self.dc_null)
    page:close()
    if not ok then error(w) end
    return { x0 = 0, y0 = 0, x1 = w, y1 = h }
end

function D:layoutDocument() end
-- km_navigation routes HintPage to the background renderer.
function D:hintPage() end
function D:getEmbeddedAnnotations() return {} end
function D:writeDocument() end

function D:register(registry)
    registry:addProvider("kmk", "application/x-komikku-chapter", self, 100)
end

return D
