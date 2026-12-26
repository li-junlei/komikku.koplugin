-- Work on one unrotated full page. Leave tiles, manual zoom and low memory to MuPDF.
local ffi = require("ffi")
local BB = require("ffi/blitbuffer")
local DC = require("ffi/drawcontext")
local Q = {}
ffi.cdef[[
typedef struct { int first; int16_t weight[24]; } KMFilter;
void km_finish(uint8_t*, int, int, int, int, int, uint8_t*, int16_t*);
void km_resize(const uint8_t*, int, uint8_t*, int, int, int,
               const KMFilter*, const KMFilter*, int, int, uint8_t*, int);
]]
local native
if ffi.arch=="arm" and ffi.os=="Linux" then
    local dir=debug.getinfo(1,"S").source:match("^@(.*/)")
    if dir then
        local ok,lib=pcall(ffi.load,dir.."km_voyage.so")
        if ok then native=lib end
    end
end
Q.accelerated=native~=nil
Q.canFinish=native~=nil and pcall(function() return native.km_finish end)
function Q.finish(bb,config)
    if not Q.canFinish or bb:getType()~=BB.TYPE_BB8 then return end
    local strength=config.comic_sharp
    if strength==nil then strength=2 end
    if strength~=2 and strength~=4 then strength=0 end
    local fs=(config.comic_dither or "fs")=="fs"
    if strength==0 and not fs then return end
    local prev=ffi.new("uint8_t[?]",bb.w)
    local errors=ffi.new("int16_t[?]",2*(bb.w+2))
    native.km_finish(ffi.cast("uint8_t*",bb.data),bb.stride,bb.w,bb.h,strength,fs and 1 or 0,prev,errors)
end
local floor, min, max = math.floor, math.min, math.max

-- Sample the source, not the padded display buffer. Retain a safety margin
-- and cap the trim so sparse title pages are not enlarged excessively.
function Q.analyze(src, crop, gamma)
    local w,h = src.w,src.h
    local data = ffi.cast("uint8_t*",src.data)
    local hist = ffi.new("int[256]")
    local l,t,r,b = w,h,0,0
    local step = max(1,floor(min(w,h)/600))
    local count = 0
    for y=0,h-1,step do
        local row = data+y*src.stride
        for x=0,w-1,step do
            local v = row[x]
            hist[v] = hist[v]+1
            count = count+1
            if v < 232 then
                l,t,r,b = min(l,x),min(t,y),max(r,x),max(b,y)
            end
        end
    end
    local lo,hi = 0,255
    local n = floor(count*0.0002)
    while n >= hist[lo] do n=n-hist[lo];lo=lo+1 end
    n = floor(count*0.0002)
    while n >= hist[hi] do n=n-hist[hi];hi=hi-1 end
    -- Do not stretch low-contrast illustrations, blank pages or night scenes.
    if hi-lo < 155 or hi < 205 or lo > 65 then lo,hi=0,255 end
    local lut = ffi.new("uint8_t[256]")
    for i=0,255 do
        lut[i]=floor(255*max(0,min(1,(i-lo)/(hi-lo)))^gamma+0.5)
    end
    if crop and r-l>w*0.60 and b-t>h*0.60 then
        local pad = max(step*2,math.ceil(min(w,h)*0.009))
        l,t=max(0,l-pad),max(0,t-pad)
        r,b=min(w,r+pad+1),min(h,b+pad+1)
        if l<=w*.16 and t<=h*.16 and w-r<=w*.16 and h-b<=h*.16 then
            return lut,l,t,r-l,b-t,lo,hi
        end
    end
    return lut,0,0,w,h,lo,hi
end

local function sinc(x)
    if x==0 then return 1 end
    x=x*math.pi
    return math.sin(x)/x
end

-- Pixel-centred Lanczos-3 downsampling and Catmull-Rom bicubic enlargement.
local function kernel(src,dst)
    local scale = src/dst
    local radius = scale>=1 and 3*scale or 2
    local taps = math.ceil(2*radius)
    assert(taps<=24 and taps<=src)
    local filters,weights = ffi.new("KMFilter[?]",dst),{}
    for i=0,dst-1 do
        local center=(i+.5)*scale-.5
        local start=max(0,min(src-taps,floor(center-radius)+1))
        filters[i].first=start
        local sum=0
        for j=0,taps-1 do
            local d=math.abs(start+j-center)
            local a=0
            if d<radius then
                if scale>=1 then a=sinc(d/scale)*sinc(d/radius)
                elseif d<1 then a=1+d*d*(1.5*d-2.5)
                else a=2+d*(-4+d*(2.5-.5*d)) end
            end
            weights[j]=a
            sum=sum+a
        end
        local total=0
        for j=0,taps-1 do
            local v=floor(weights[j]*4096/sum+.5)
            filters[i].weight[j]=v
            total=total+v
        end
        local mid=floor(center+.5)-start
        filters[i].weight[mid]=filters[i].weight[mid]+4096-total
    end
    return filters,taps
end

local function tone(src,lut)
    local data=ffi.cast("uint8_t*",src.data)
    for i=0,255 do
        if lut[i]~=i then
            for y=0,src.h-1 do
                local row=data+y*src.stride
                for x=0,src.w-1 do row[x]=lut[row[x]] end
            end
            return
        end
    end
end

function Q.scale(src,out,lut,left,top,w,h)
    if w==out.w and h==out.h and w==src.w and h==src.h then
        tone(src,lut)
        out:blitFrom(src)
        return true
    end
    local scale=min(out.w/w,out.h/h)
    local dw,dh=floor(w*scale+.5),floor(h*scale+.5)
    if not native or dw<32 or dh<32 or dw*4<w or dh*4<h or min(w,h)<32 then return false end
    local ox,oy=floor((out.w-dw)/2),floor((out.h-dh)/2)
    local fx,nx=kernel(w,dw)
    local fy,ny=kernel(h,dh)
    local ring=ffi.new("uint8_t[?]",ny*dw)
    tone(src,lut)
    local input=ffi.cast("uint8_t*",src.data)+top*src.stride+left
    local output=ffi.cast("uint8_t*",out.data)+oy*out.stride+ox
    out:fill(BB.COLOR_WHITE)
    native.km_resize(input,src.stride,output,out.stride,dw,dh,fx,fy,nx,ny,ring,w)
    return true
end

function Q.adjust(out,config)
    if out:getType()==BB.TYPE_BB8 then
        tone(out,Q.analyze(out,false,config.comic_gamma or 1))
    end
end

function Q.draw(page,dc,out,x,y,pixels,config)
    if not native or not pixels or dc.rotate~=0 or x~=0 or y~=0 or dc.background_cleanup
        or out:getType()~=BB.TYPE_BB8 or out.w*out.h>1800000 then return false end
    local w,h=pixels.w,pixels.h
    if min(w,h)<64 or w*h>5000000 or max(w,h)>4096 then return false end
    local pw,ph=page:getSize(dc)
    if math.abs(pw-out.w)>2 or math.abs(ph-out.h)>2 or math.abs(pw*h/(ph*w)-1)>.003 then return false end
    local free=require("km_image").memory()
    if not free or free<96 then return false end
    local src=page:draw_new(DC.new(0,dc.zoom*w/pw),w,h,0,0)
    if src:getType()~=BB.TYPE_BB8 then src:free();return false end
    local function render()
        local gamma=(config.comic_gamma or 1)*(dc.gamma>0 and dc.gamma or 1)
        return Q.scale(src,out,Q.analyze(src,config.comic_trim~=false,gamma))
    end
    local ok,result=pcall(render)
    src:free()
    if not ok then error(result) end
    return result
end
return Q
