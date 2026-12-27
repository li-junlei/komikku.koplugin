def install(Checks):
    def test_cross_chapter_uses_edges_and_manual_open_resumes(self):
        self.lua.execute(b'''
            local entries,settings={},{}
            local cache={directory=function(_,url) return "/"..url end,
                stopPrefetch=function()end,markRead=function()end,requestEviction=function()end,
                hasPage=function()return true end}
            package.loaded.km_app={config={},cache=cache,current=function()return {page=2} end}
            package.loaded.km_sync={}
            package.loaded.km_http={}
            package.loaded.km_files={read=function(p)return p:sub(2,2) end}
            package.loaded.json={decode=function(k)return {address=k,chapter_key=k,manga_key="m",
                title="M "..string.char(194,183).." "..k,pages={1,2,3,4,5}} end}
            package.loaded["ui/widget/container/widgetcontainer"]={extend=function(_,o)return o end}
            package.loaded["ui/widget/menu"]={}
            package.loaded["ui/widget/infomessage"]={}
            package.loaded["ui/trapper"]={wrap=function(_,f)f()end}
            package.loaded["ui/uimanager"]={nextTick=function(_,f)f()end}
            package.loaded["ui/network/manager"]={}
            package.loaded.docsettings={open=function()return {
                saveSetting=function(_,k,v)settings[k]=v end,flush=function()end} end}
            package.loaded.km_document={}
            package.loaded.km_ahead={handoff=function()end}
            local function record(_,path,flag)
                entries[#entries+1]=path..settings.last_page
                assert(flag)
            end
            package.loaded["apps/reader/readerui"]={showReader=record}
            local p=require("main")
            p.ui={switchDocument=record,getCurrentPage=function()return 5 end}
            p.document={is_open=true}
            local a={key="a",order=2,name="a",url="a"}
            local b={key="b",order=1,name="b",url="b"}
            local m={key="m",title="M",chapters={b,a}}
            package.loaded.km_app.find=function(_,_,key)return m,key=="a" and a or b end
            p.manga,p.chapter=m,a
            assert(p:turnChapter(1))
            p.chapter=b
            assert(p:turnChapter(-1))
            p:openChapter(m,b)
            assert(table.concat(entries,",")=="/b/chapter.kmk1,/a/chapter.kmk5,/b/chapter.kmk3")
            assert(not p:turnChapter(1))
            package.loaded.km_app.config.comic_continuous=false
            assert(not p:turnChapter(-1))
        ''')

    def test_bad_page_only_one_automatic_retry(self):
        self.lua.execute(b'''
            local starts,menus=0,0
            package.loaded["ui/network/manager"]={isConnected=function()return true end}
            package.loaded["ui/uimanager"]={}
            package.loaded["ui/widget/progressbardialog"]={new=function(_,o)return o end}
            package.loaded.km_app={cache={hasPage=function()return true end,
                stopPrefetch=function()end,startPages=function(_,m,d,pages,replace)
                    starts=starts+1
                    assert(replace and #pages==1 and pages[1]==2)
                    return nil
                end}}
            local o={ui={getCurrentPage=function()return 2 end},
                document={is_open=true,km_manifest={pages={1,2,3}},km_bad_page=2},
                menu=function(_,title,items)assert(#items==4);menus=menus+1 end}
            local P=require("km_pageload")
            P.start(o)
            assert(starts==1 and menus==1 and not o.page_wait)
            o.blocked_page=nil
            P.start(o)
            assert(starts==1 and menus==2)
        ''')

    def test_turn_only_on_full_page_boundaries(self):
        self.lua.execute(b'''
            local doc={is_open=true,is_komikku=true}
            local p={onGotoPageRel=function() return "native" end,number_of_pages=4,
                current_page=1,visible_area={w=10,h=20},page_area={w=10,h=20}}
            local ui={paging=p,document=doc}
            local owner={chapter={},turnChapter=function(self,d) self.d=d;return true end}
            require("km_navigation").install(ui,doc,owner)
            assert(p:onGotoPageRel(-1)==true and owner.d==-1)
            assert(p:onGotoPageRel(1)=="native")
            p.current_page=4
            assert(p:onGotoPageRel(1,true)=="native")
            p.page_area.h=21
            assert(p:onGotoPageRel(1)=="native")
            p.page_area.h=20
            assert(p:onGotoPageRel(1)==true and owner.d==1)
            doc.is_open=false
            assert(p:onGotoPageRel(1)=="native")
        ''')

    def test_dynamic_window_and_refill(self):
        self.lua.execute(b'''
            package.loaded.util={makePath=function() end}
            package.loaded["libs/libkoreader-lfs"]={}
            package.loaded["ui/network/manager"]={isConnected=function() return true end}
            local c=require("km_cache").new("/tmp",{})
            assert(c:window("a",1,0,200).count==3)
            c:window("a",2,1,200)
            assert(c:window("a",3,2,200).count==6)
            local w=c:window("a",2,3,200)
            assert(w.count==2 and w.step==-1)
            c.slow_until=12
            assert(c:window("a",3,5,200).count==5)
            assert(c:window("a",4,6,95).count==0)
            assert(c:window("a",5,7,120).count==1)
            local ready=1
            function c:hasPage(_,n) return n<=ready end
            function c:startPages(_,_,pages) self.pages=pages end
            c.pid,c.prefetch_dir,c.prefetch_pages=1,"b",{[2]=true}
            c:fillWindow({pages={1,2,3,4}},"b",{page=1,count=3,step=1})
            assert(c.pending_window and not c.pages)
            ready,c.pid=2,nil
            c.pending_window()
            assert(table.concat(c.pages,",")=="3,4")
        ''')

    def test_sparse_download_progress_constant_idle_cost(self):
        self.lua.execute(b'''
            package.loaded.util={makePath=function() end}
            local calls,filled=0,1
            package.loaded["libs/libkoreader-lfs"]={attributes=function(p)
                calls=calls+1
                local n=tonumber(p:match("(%d+)%.png$"))
                if n and (n<=filled or n%2==1) then return 10 end
            end}
            local c=require("km_cache").new("/tmp",{})
            local m,cursor={pages={}},{}
            for i=1,300 do m.pages[i]=i end
            assert(c:downloadProgress(m,"x",cursor)==150)
            calls=0
            for i=1,180 do c:downloadProgress(m,"x",cursor) end
            assert(calls==360)
            filled=298
            local done,total,n=c:downloadProgress(m,"x",cursor)
            assert(done==299 and total==300 and n==300)
            filled=300
            assert(c:downloadProgress(m,"x",cursor)==300)
        ''')

    def test_voyage_update_selection(self):
        self.lua.execute(b'''
            local u=require("km_update")
            local data={tag_name="v0.9.0",assets={}}
            package.loaded.json={decode=function() return data end}
            for _,suffix in ipairs({".zip","-voyage.zip"}) do
                local name="komikku-koplugin-0.9.0"..suffix
                table.insert(data.assets,{name=name,size=500,digest="sha256:"..string.rep("1",64),
                    browser_download_url="https://github.com/"..u.repository.."/releases/download/v0.9.0/"..name})
            end
            u.voyage=function() return false end
            assert(not u.release("","0.8.0").voyage)
            u.voyage=function() return true end
            assert(u.release("","0.8.0").url:match("voyage%.zip$"))
            data.assets[2]=nil
            assert(not pcall(u.release,"","0.8.0"))
        ''')

    for name, fn in list(locals().items()):
        if name.startswith('test_'):
            setattr(Checks, name, fn)
