-- One browsing session. Komga reshuffles on every random request, so take a
-- random first batch, then visit stable server pages once in shuffled order.
local C=require("km_catalog")
local R={}
R.__index=R

local function shuffle(list,first)
    for i=#list,first+1,-1 do
        local j=math.random(first,i)
        list[i],list[j]=list[j],list[i]
    end
end

function R.new(config,filters)
    local stable={}
    for k,v in pairs(filters) do stable[k]=v end
    stable.sort="title"
    return setmetatable({filters=stable,items={},seen={},blocks={},fixed=0,
        size=config.library_view=="covers" and 48 or 50},R)
end

-- Run in a worker. Only the parent commits batches, so a cancelled request
-- cannot advance the permutation or consume any titles.
function R:fetch(config,limit)
    if not self.total then
        local first={}
        for k,v in pairs(self.filters) do first[k]=v end
        first.sort="random"
        local result=C.browse(config,first,1,self.size)
        local count=result.total
        assert(type(count)=="number" and count>=#result.items and count==math.floor(count)
            and count<=self.size*result.pages,"Komga 书目总数无效")
        return {items=result.items,total=count}
    end
    local items,added,used={},{},0
    while #self.items+#items<math.min(limit,self.total) and used<#self.blocks do
        local block=self.blocks[#self.blocks-used]
        local result=C.browse(config,self.filters,block,self.size)
        used=used+1
        for _,m in ipairs(result.items) do
            if not self.seen[m.id] and not added[m.id] then
                items[#items+1]=m
                added[m.id]=true
            end
        end
    end
    return {items=items,used=used}
end

function R:append(batch)
    if batch.total then
        self.total=batch.total
        for n=1,math.ceil(self.total/self.size) do self.blocks[n]=n end
        shuffle(self.blocks,1)
    else
        for _=1,batch.used do table.remove(self.blocks) end
    end
    for _,m in ipairs(batch.items) do
        if not self.seen[m.id] and #self.items<self.total then
            self.items[#self.items+1]=m
            self.seen[m.id]=true
        end
    end
    -- Freeze visible pages and the covers already being downloaded.
    shuffle(self.items,self.fixed+1)
    if #self.blocks==0 then self.total=#self.items end
end

function R:page(page,size)
    if not self.total then return end
    local pages=math.max(1,math.ceil(self.total/size))
    page=math.max(1,math.min(pages,page))
    local last=math.min(page*size,self.total)
    if last>#self.items then return end
    local items,ahead={},{}
    for n=(page-1)*size+1,last do items[#items+1]=self.items[n] end
    if size==6 then
        for n=last+1,math.min(#self.items,last+6) do ahead[#ahead+1]=self.items[n] end
    end
    self.fixed=math.max(self.fixed,last+#ahead)
    return {items=items,page=page,pages=pages,page_size=size,ahead=ahead}
end

return R
