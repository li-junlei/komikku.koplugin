"""Regression cases through the production bookshelf, storage and update paths."""


def install(Checks):
    def test_refresh_additional_chapters_preserves_progress_and_orders_navigation(self):
        self.setup_standalone()
        self.lua.execute(b'''
            local function build(n)
                local books={}
                for i=1,n do books[i]={id='B'..i,media={},metadata={number=tostring(i),numberSort=i,title='Chapter'..i}} end
                return C.build(config,C.defaultTemplate(config),{kind='series',id='ONE',title='One'},
                    {metadata={title='One'}},books)
            end
            local m=build(2);App:remember(m);App:addToShelf(m,-1)
            App:record(m,m.chapters[2],5,10,'/cache')
            config.webdav_url='https://dav';local remote
            require('km_http').request=function(_,_,method,_,body)
                if method=='GET' then return remote,remote and 200 or 404,{etag='"v"'} end
                remote=body;return '',204,{}
            end
            App:sync(worker)
            App:remember(build(4))
            App:sync(worker)
            local fresh=App:find(m.key)
            table.sort(fresh.chapters,function(a,b) return a.order>b.order end)
            for i,c in ipairs(fresh.chapters) do assert(c.url:sub(-1)==tostring(i)) end
            assert(App:current(fresh,fresh.chapters[1]).page==4)
        ''')

    def test_remote_category_delete_and_rename_are_not_recreated(self):
        self.setup_standalone()
        self.lua.execute(b'''
            local m=candidate('ONE');App:remember(m);App:addToShelf(m,App:addCategory('Old'))
            config.webdav_url='https://dav'
            local remote,puts=nil,0
            require('km_http').request=function(_,_,method,_,body)
                if method=='GET' then return remote,remote and 200 or 404,{etag='"v"'} end
                remote=body;puts=puts+1;return '',204,{}
            end
            App:sync(worker)
            local fields=S.decode(remote,true).fields
            for i,f in ipairs(fields) do
                if f.id==2 then fields[i]={id=2,wire=2,value=P.encode(P.set(P.parse(f.value),1,2,'Renamed'))} end
            end
            remote=P.encode(fields);local before=puts
            App:sync(worker)
            assert(puts==before and #App.shelf.categories==1 and App.shelf.categories[1].name=='Renamed')
            local out={};for _,f in ipairs(S.decode(remote,true).fields) do
                if f.id~=2 then out[#out+1]=f end
            end
            remote=P.encode(out);App:sync(worker)
            assert(puts==before and #App.shelf.categories==0)
            App:addCategory('New');App:sync(worker)
            assert(#S.decode(remote,true).categories==1 and S.decode(remote,true).categories[1].name=='New')
        ''')

    def test_favorite_exchange_preserves_unknown_fields_remote_progress_and_is_idempotent(self):
        self.setup_standalone()
        self.lua.execute(b'''
            local m=candidate('ONE');App:remember(m);App:addToShelf(m,-1)
            local fields=P.setint(m.fields,100,0)
            for i,f in ipairs(fields) do if f.id==16 then
                local cf=P.setint(P.parse(f.value),12,20);cf=P.setint(cf,6,8)
                cf[#cf+1]={id=800,wire=2,value='preserve note'}
                fields[i]={id=16,wire=2,value=P.encode(cf)}
            end end
            local remote=P.encode({{id=1,wire=2,value=P.encode(fields)},{id=1700,wire=2,value='opaque'}})
            config.webdav_url='https://dav';local puts=0
            require('km_http').request=function(_,_,method,_,body,headers)
                if method=='GET' then return remote,200,{etag='"v"'} end
                assert(headers['If-Match']=='"v"');remote=body;puts=puts+1;return '',204,{}
            end
            App:sync(worker)
            local saved=App:find(m.key)
            assert(saved.favorite and saved.chapters[1].version==20 and saved.chapters[1].page==8)
            assert(P.get(saved.chapters[1].fields,800)=='preserve note')
            assert(P.get(S.decode(remote,true).fields,1700)=='opaque')
            local before=remote;App:sync(worker);assert(remote==before and puts==1)
            local new=candidate('TWO');App:remember(new);App:addToShelf(new,-1);App:sync(worker)
            assert(#App.shelf.mangas==2 and P.get(S.decode(remote,true).fields,1700)=='opaque')
            assert(not pcall(App.addToShelf,App,new,99))
        ''')

    def test_corrupt_shelf_preserved_and_recovered_without_blocking_initialization(self):
        self.setup_standalone()
        self.lua.execute(b'''
            local m=candidate('ONE');App:remember(m);App:addToShelf(m,-1)
            App:addCategory('BackupCheckpoint')
            local valid=files[App.root..'/shelf.proto.bak']
            files[App.root..'/shelf.proto']=string.char(255)
            package.loaded.km_app=nil;App=require('km_app');App:init()
            assert(App.shelf_error and #App.shelf.mangas==1)
            assert(not pcall(App.addCategory,App,'DoNotOverwrite'))
            assert(files[App.root..'/shelf.proto']==string.char(255))
            App:restoreShelf();assert(not App.shelf_error and files[App.root..'/shelf.proto']==valid)
            assert(files[App.root..'/shelf-corrupt-'..os.time()..'.proto']==string.char(255))
            files[App.root..'/shelf.proto']=string.char(255);files[App.root..'/shelf.proto.bak']=nil
            package.loaded.km_app=nil;App=require('km_app');App:init()
            assert(App.shelf_error and not pcall(App.restoreShelf,App))
        ''')

    def test_small_progress_journal_replays_after_restart_and_skips_duplicate_redraws(self):
        self.setup_standalone()
        self.lua.execute(b'''
            local m=candidate('ONE');App:remember(m);App:addToShelf(m,-1)
            local full,writes=files[App.root..'/progress.lua'],0
            local write=package.loaded.km_files.write
            package.loaded.km_files.write=function(p,b) writes=writes+1;write(p,b) end
            App:record(m,m.chapters[1],4,10,'/cache')
            assert(writes==1 and files[App.root..'/progress.lua']==full)
            App:record(m,m.chapters[1],4,10,'/cache');assert(writes==1)
            package.loaded.km_app=nil;App=require('km_app');App:init()
            local fresh=App:find(m.key)
            assert(App:current(fresh,fresh.chapters[1]).page==3 and App.state.last.manga==m.key)
            App:saveState();assert(files[App.root..'/current-progress.lua']=='')
            package.loaded.km_app=nil;App=require('km_app');App:init()
            assert(App:current(fresh,fresh.chapters[1]).page==3)
        ''')

    def test_catalog_cleanup_retains_downloads_progress_and_resume(self):
        self.setup_standalone()
        self.lua.execute(b'''
            local a,b,c=candidate('A'),candidate('B'),candidate('C')
            App:remember(a);App:remember(b);App:remember(c)
            App:record(a,a.chapters[1],3,10,'/cache')
            assert(App:pruneCatalog({{manifest={manga_key=b.key}}})==1)
            assert(App:find(a.key) and App:find(b.key) and not App:find(c.key))
        ''')

    def test_shelf_search_sort_and_read_download_filters(self):
        self.setup_standalone()
        self.lua.execute(b'''
            local a,b=candidate('Alpha'),candidate('Beta')
            App:remember(a);App:addToShelf(a,-1);App:remember(b);App:addToShelf(b,-1)
            App:record(a,a.chapters[1],10,10,'/cache')
            App.cache.directory=function(_,url) return url end
            local S=require('km_shelf_filter');local mangas=App.shelf.mangas
            assert(S.select(App,mangas,{search='ALP'})[1].key==a.key)
            assert(S.select(App,mangas,{status='read'})[1].key==a.key)
            local unread=S.select(App,mangas,{status='unread'});assert(#unread==1 and unread[1].key==b.key)
            assert(S.select(App,mangas,{sort='recent'})[1].key==a.key)
            assert(S.select(App,mangas,{sort='title'})[1].key==a.key)
            local downloaded=S.select(App,mangas,{status='downloaded'},{[b.chapters[1].url]=true})
            assert(#downloaded==1 and downloaded[1].key==b.key)
        ''')

    def test_cache_batches_yield_and_protect_newly_opening_chapter(self):
        self.lua.execute(b'''
            local queue={}
            package.loaded['ui/uimanager']={scheduleIn=function(_,_,fn) queue[#queue+1]=fn end}
            package.loaded['libs/libkoreader-lfs']={}
            package.loaded.util={makePath=function() end}
            local C=require('km_cache').new('/cache',{})
            local completed,n=false,0
            C:runBatched(function(step) for i=1,100 do step();n=n+1 end return n end,
                function(ok,value) assert(ok and value==100);completed=true end)
            assert(n==0 and not completed)
            table.remove(queue,1)();assert(n<100 and not completed)
            while #queue>0 do table.remove(queue,1)() end
            assert(completed)
            C.opening_dir='/cache/abc';assert(not pcall(C.removeDir,C,'/cache/abc'))
        ''')

    def test_background_sync_does_not_trap_ui_and_reaps_timeout(self):
        self.lua.execute(b'''
            local files,queue={},{}
            local clock,done,child,standby=0,false,nil,0
            os.time=function() return clock end
            os.remove=function(p) files[p]=nil end
            package.loaded.km_files={write=function(p,v) files[p]=v end,read=function(p) return files[p] end}
            package.loaded['ui/uimanager']={scheduleIn=function(_,_,fn) queue[#queue+1]=fn end,
                preventStandby=function() standby=standby+1 end,allowStandby=function() standby=standby-1 end,
                show=function() error('No input-trapping dialog allowed') end}
            package.loaded['ffi/util']={runInSubProcess=function(fn,pipe) assert(not pipe);child=fn;return 1 end,
                isSubProcessDone=function() return done end,terminateSubProcess=function() done=true end}
            local B=require('km_background')
            local result
            local co=coroutine.create(function() result=B.run(function() return {bytes='ok'} end,'/data') end)
            assert(coroutine.resume(co));assert(standby==1 and not result)
            table.remove(queue,1)();assert(not result)
            child();done=true;table.remove(queue,1)()
            assert(result.bytes=='ok' and standby==0 and coroutine.status(co)=='dead')
            done=false;local success,err
            co=coroutine.create(function() success,err=pcall(B.run,function() end,'/data') end)
            assert(coroutine.resume(co));clock=181;table.remove(queue,1)();table.remove(queue,1)()
            assert(not success and err and standby==0)
        ''')

    def test_local_update_requires_matching_manifest_and_rejects_downgrade(self):
        self.lua.execute(b'''
            local manifest={tag_name='v0.6.0',assets={{name='komikku-koplugin-0.6.0.zip',size=3,
                digest='sha256:'..string.rep('a',64),browser_download_url=
                'https://github.com/li-junlei/komikku.koplugin/releases/download/v0.6.0/komikku-koplugin-0.6.0.zip'}}}
            local sizes={['/downloads/update.json']=300,['/downloads/komikku-koplugin-0.6.0.zip']=3}
            package.loaded['libs/libkoreader-lfs']={attributes=function(p) return sizes[p] end}
            package.loaded.km_files={read=function(p) assert(p=='/downloads/update.json');return '{}' end}
            package.loaded.json={decode=function() return manifest end}
            package.loaded.km_http={request=function() error('Offline install must not access network') end}
            local U=require('km_update');local path='/downloads/komikku-koplugin-0.6.0.zip'
            assert(U.localRelease(path,'0.5.1').version=='0.6.0')
            assert(U.localRelease(path,'0.6.0').version=='0.6.0')
            assert(not pcall(U.localRelease,path,'0.7.0'))
            sizes['/downloads/update.json']=nil;assert(not pcall(U.localRelease,path,'0.5.1'))
            sizes['/downloads/update.json']=300;sizes[path]=2;assert(not pcall(U.localRelease,path,'0.5.1'))
        ''')

    def test_large_page_transport_keeps_limits_separate_and_reports_failure(self):
        self.lua.execute(b'''
            package.loaded['socket.url']={parse=function() return {scheme='https',host='server'} end,
                build=function() return 'http://server/page' end}
            package.loaded.mime={b64=function() return 'auth' end}
            package.loaded.ltn12={source={string=function(s) return s end}}
            package.loaded.socketutil={set_timeout=function() end,reset_timeout=function() end}
            package.loaded['ffi/util']={fsyncOpenedFile=function() end}
            local fail_write=false
            io.open=function() return {write=function(self) return not fail_write and self or nil end,close=function() return true end} end
            os.remove=function() end;os.rename=function() return true end
            local count=40
            local chunk=string.rep('x',1024*1024)
            package.loaded['socket.http']={request=function(req)
                for i=1,count do local ok,err=req.sink(chunk);if not ok then return nil,err end end
                return 1,200,{}
            end}
            local H=require('km_http')
            local bytes,code=H.request({},'komga','GET','https://server/page',nil,nil,'/page')
            assert(bytes==40*1024*1024 and code==200)
            local ok,err=pcall(H.request,{},'github','GET','https://server/page',nil,nil,'/zip')
            assert(not ok and err:find('32 MiB',1,true))
            count=257
            ok,err=pcall(H.request,{},'komga','GET','https://server/page',nil,nil,'/page')
            assert(not ok and err:find('256 MiB',1,true))
            count=1;fail_write=true
            assert(not pcall(H.request,{},'komga','GET','https://server/page',nil,nil,'/page'))
        ''')

    def test_closed_menus_release_references_and_open_shelf_does_not_wait_for_sync(self):
        self.setup_standalone()
        self.lua.execute(b'''
            local queue,shown={},{}
            local W={};function W:extend(o) self.__index=self;return setmetatable(o or {},self) end
            function W:new(o) return self:extend(o) end
            function W:onCloseWidget() self.closed=true end
            package.loaded['ui/widget/container/widgetcontainer']=W
            package.loaded['ui/widget/menu']=W;package.loaded['ui/widget/infomessage']=W
            package.loaded['ui/uimanager']={show=function(_,w) shown[#shown+1]=w end,
                close=function(_,w) if w.onCloseWidget then w:onCloseWidget() end end,
                nextTick=function(_,f) queue[#queue+1]=f end}
            package.loaded['ui/network/manager']={isConnected=function() return true end}
            package.loaded['ui/trapper']={}
            package.loaded.device={screen={getWidth=function() return 758 end}}
            local plugin=require('main'):new{}
            for i=1,30 do local menu=plugin:menu('Menu',{});menu.close_callback() end
            assert(#App.menus==0)
            plugin:menu('A',{});plugin:menu('B',{});plugin:closeMenus();assert(#App.menus==0)
            local opened,synced=false,false
            function plugin:shelf() opened=true end
            function plugin:sync(_,automatic) assert(opened and automatic);synced=true end
            config.webdav_url='https://dav';plugin:openShelf()
            assert(opened and not synced);table.remove(queue,1)();assert(synced)
        ''')

    def test_silent_sync_refreshes_visible_shelf_and_keeps_failure_for_status(self):
        self.setup_standalone()
        self.lua.execute(b'''
            local W={};function W:extend(o) self.__index=self;return setmetatable(o or {},self) end
            function W:new(o) return self:extend(o) end
            package.loaded['ui/widget/container/widgetcontainer']=W
            package.loaded['ui/widget/menu']=W;package.loaded['ui/widget/infomessage']=W
            local visible={};local shown=0
            package.loaded['ui/uimanager']={getTopmostVisibleWidget=function() return visible end,
                show=function() shown=shown+1 end}
            package.loaded['ui/network/manager']={isConnected=function() return true end}
            package.loaded['ui/trapper']={wrap=function(_,f) f() end}
            package.loaded.km_background={run=function(f) return f() end}
            local plugin=require('main'):new{}
            plugin.shelf_menu=visible;local refreshes=0
            function plugin:shelf() refreshes=refreshes+1 end
            config.webdav_url='https://dav'
            local remote
            require('km_http').request=function(_,_,method,_,body)
                if method=='GET' then return remote,remote and 200 or 404,{etag='"v"'} end
                remote=body;return '',204,{}
            end
            plugin:sync(nil,true)
            assert(not App.syncing and refreshes==1 and shown==0 and App.state.last_sync)
            visible={};plugin:sync(nil,true);assert(refreshes==1 and shown==0)
            local m=candidate('ONE');App:remember(m);App:addToShelf(m,-1)
            require('km_http').request=function() error('network unavailable') end
            plugin:sync(nil,true)
            assert(not App.syncing and shown==0 and App.state.sync_error:find('network unavailable',1,true))
            assert(App:find(m.key).favorite and next(App.state.shelf_changes))
            local items
            function plugin:menu(_,values) items=values end
            plugin:status();assert(items[#items].callback)
        ''')

    for name, fn in list(locals().items()):
        if name.startswith('test_'):
            setattr(Checks, name, fn)
