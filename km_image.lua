local M = {}

local function read(path)
    local f = io.open(path, "rb")
    if not f then return "" end
    local s = f:read("*a")
    f:close()
    return s or ""
end

function M.memory()
    local s = read("/proc/meminfo")
    local function kb(key) return tonumber(s:match("%f[%a]"..key..":%s*(%d+)")) or 0 end
    local n = kb("MemAvailable")
    if n == 0 then n = kb("MemFree")+kb("Buffers")+kb("Cached")-kb("Shmem") end
    return n > 0 and math.floor(n/1024) or nil
end

function M.ahead(n)
    n = n or M.memory()
    if not n then return 2 end
    if n < 96 then return 0 end
    return n < 180 and 1 or 2
end

function M.log(event, page)
    local status = read("/proc/self/status")
    local rss = status:match("VmRSS:%s*(%d+)") or "?"
    local peak = status:match("VmHWM:%s*(%d+)") or "?"
    local ok, logger = pcall(require, "logger")
    if ok and logger.info then
        logger.info("Komikku",event,"page",page,"availableMiB",M.memory() or "?","RSS_KiB",rss,"peak_KiB",peak)
    end
end

local function be(s)
    local v = 0
    for i=1,#s do v = v*256+s:byte(i) end
    return v
end

-- Read frame dimensions without trusting the cache filename or decoding pixels.
local function header(f)
    local magic = f:read(8)
    if not magic then return end
    if magic == "\137PNG\r\n\26\n" then
        f:seek("set",16)
        return "png",be(f:read(4)),be(f:read(4))
    end
    if magic:sub(1,2) ~= "\255\216" then return end
    f:seek("set",2)
    for _=1,512 do
        if f:read(1) ~= "\255" then break end
        local marker = f:read(1)
        while marker == "\255" do marker = f:read(1) end
        local m = marker:byte()
        if m == 218 or m == 217 then break end
        local len = be(f:read(2))
        if len < 2 then break end
        if m >= 192 and m <= 207 and m ~= 196 and m ~= 200 and m ~= 204 then
            f:read(1)
            local h = be(f:read(2))
            return "jpeg",be(f:read(2)),h
        end
        assert(f:seek("cur",len-2))
    end
    error("Invalid JPEG frame")
end

function M.scale(w,h,width)
    local n = math.min(8, math.ceil(width*1.5*8/w))
    while n > 0 and math.ceil(w*n/8)*math.ceil(h*n/8) > 8000000 do n=n-1 end
    return n
end

function M.clear(doc)
    doc.km_pixels=nil
    if doc.km_preview then os.remove(doc.km_preview); doc.km_preview=nil end
    doc.km_source=nil
end

local function quote(s) return "'"..s:gsub("'","'\\''").."'" end

function M.prepare(doc,path,page,original)
    if doc.km_source == path and not original then return doc.km_preview end
    M.clear(doc)
    local f = io.open(path,"rb")
    if not f then return path end
    local ok,kind,w,h = pcall(header,f)
    f:close()
    assert(ok,"Invalid image header")
    if not kind then return path end
    doc.km_pixels = {w=w,h=h}
    assert(w>0 and h>0,"Invalid image size")
    local free = M.memory()
    if doc.km_worker and (not free or free<144 or
        ((original or kind~="jpeg") and w*h>8000000)) then
        error("Skip speculative decode")
    end
    if original or kind ~= "jpeg" or w*h <= 4000000 then
        assert(not free or w*h*7/1048576+64 < free,"Insufficient memory")
        return path
    end
    local screen = require("device").screen
    local n = M.scale(w,h,math.min(screen:getWidth(),screen:getHeight()))
    assert(n>0 and (not free or free>64),"Image too large")
    if n==8 then return path end
    -- Voyage djpeg performs scaled IDCT. A single tmpfs PGM avoids lossy re-encoding.
    local tmp = doc.km_worker or assert(os.tmpname())
    local command = "ulimit -f 16384 && /usr/bin/djpeg -grayscale -scale "..n.."/8 -outfile "..quote(tmp).." "..quote(path)
    local status = os.execute(command)
    local out = io.open(tmp,"rb")
    local size = out and out:seek("end")
    if out then out:close() end
    local expected = math.ceil(w*n/8)*math.ceil(h*n/8)
    if status~=0 or not size or size<expected or size>expected+128 then
        os.remove(tmp)
        error("Scaled decode failed")
    end
    doc.km_preview,doc.km_source=tmp,path
    doc.km_pixels={w=math.ceil(w*n/8),h=math.ceil(h*n/8)}
    M.log("scaled "..n.."/8",page)
    return tmp
end
-- Called in the download worker, before replacing the only copy on disk.
function M.validate(path,number)
    local tmp,image,page={}
    local ok=pcall(function()
        local source=M.prepare(tmp,path,number,false)
        assert(tmp.km_pixels)
        image=require("ffi/mupdf").openDocument(source)
        image:setColorRendering(false)
        page=image:openPage(1)
        local dc=require("ffi/drawcontext").new()
        local w,h=page:getSize(dc)
        assert(w>0 and h>0)
        dc:setZoom(64/math.max(w,h))
        local BB=require("ffi/blitbuffer")
        local bb=BB.new(64,64,BB.TYPE_BB8)
        page:draw(dc,bb,0,0,0)
        bb:free()
    end)
    if page then pcall(page.close,page) end
    if image then pcall(image.close,image) end
    M.clear(tmp)
    assert(ok,"新图片无法解码，已保留原文件")
end
return M
