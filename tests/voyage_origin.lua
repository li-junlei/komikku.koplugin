-- Use a disposable directory, first with "write", then in a fresh process with "read".
require("setupkoenv")
local root=assert(arg[1])
assert(root:match("^/tmp/kmorigin%w+$"))
package.path=root.."/?.lua;"..package.path
local app={root=root,config={library_view="covers"},cache={directory=function()return "account" end},
    find=function()end}
package.loaded.km_app=app
package.loaded["ui/uimanager"]={}
package.loaded["ui/network/manager"]={}
package.loaded["ui/trapper"]={}
local O=require("km_origin")
local m={key="a"}
if arg[2]=="write" then
    local f={sort="random",search="test",descending=true}
    local r=require("km_random").new(app.config,f)
    r.total=120
    r.blocks={2,1}
    for i=1,96 do r.items[i]={id=tostring(i),title="title"..i} end
    assert(O.save(m,O.library{filters=f,random=r,result=r:page(8,6),query="test"}))
else
    local owner={}
    function owner:coverShelf(items,_,_,_,ctx)
        assert(ctx.page==8 and ctx.pages==20 and #items==6)
        for i=1,6 do assert(items[i].id==tostring(42+i)) end
        self.ok=true
    end
    O.restore(owner,assert(O.read(m)),function()error("network")end)
    assert(owner.ok and app.config.library_filters.descending)
    app.config.shelf_filter={search="test"}
    local b={key="b"}
    assert(O.save(b,O.shelf(2,3)))
    assert(not O.read(m))
    function owner:shelf(category,page) assert(category==2 and page==3) end
    O.restore(owner,O.read(b))
    local storage=require("km_storage")
    local returned
    storage.show=function(_,offline,_,_,page) returned=offline and page end
    assert(O.save(b,{kind="storage",offline=true,page=4}))
    O.restore(owner,O.read(b))
    assert(returned==4)
    local list={filters={search="example"},view="list",kind="library",inner=2,
        result={page=2,pages=3,page_size=50,items={{title="test"}}}}
    function owner:menu(_,items)
        return {page_num=4,onGotoPage=function(_,page) returned=page end}
    end
    assert(O.save(b,list))
    O.restore(owner,O.read(b),function()error("network")end)
    assert(returned==2 and app.config.library_filters.search=="example")
    app.cache.directory=function()return "other" end
    assert(not O.read(b))
end
print("ORIGIN_OK",arg[2])
