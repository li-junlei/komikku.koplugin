"""Additional Komga library tests, executed by run_tests.py with the same LuaJIT runtime."""
import struct
import urllib.parse


def install(Checks, backup, chapter, field):
    def test_lan_alias_restricts_hosts_and_paths(self):
        self.lua.execute(b'''
            local L=require("km_lan")
            local host,port,url=L.parse("http://192.168.1.2:25600/books/")
            assert(host=="192.168.1.2" and port==25600 and url=="http://192.168.1.2:25600/books")
            for _,bad in ipairs({"127.0.0.1:80","172.32.0.1:80","10.1.1.256:80","8.8.8.8:80",
                "10.0.0.2:0","10.1.2.3:8080@evil","10.0.1.2:80/../a","10.0.0.1:65536"}) do
                assert(not pcall(L.parse,"http://"..bad))
            end
            local c={komga_url="https://server/base"}
            assert(not L.route(c,"https://server/base2/api/v1/books",error))
            assert(not L.route(c,"https://other/base/api/v1/books",error))
        ''')

    def test_lan_route_is_komga_get_only(self):
        self.lua.execute(b'''
            local count=0
            package.loaded.km_lan={route=function(_,address)
                count=count+1;return "data",200,{}
            end}
            package.loaded["socket.url"]={parse=function()error("ordinary transport")end}
            local H=require("km_http")
            local c={komga_lan_enabled=true,komga_lan_pin="test",komga_lan_url="alias"}
            assert(H.request(c,"komga","GET","https://server/api/v1/books")=="data")
            for _,kind in ipairs({"webdav","github"})do assert(not pcall(H.request,c,kind,"GET","url")) end
            assert(not pcall(H.request,c,"komga","POST","url"))
            c.komga_lan_enabled=false
            assert(not pcall(H.request,c,"komga","GET","url"))
            assert(count==1)
        ''')

    def test_settings_cleanup_preserves_descending_and_legacy_read_scope(self):
        self.lua.execute(b'''
            local A=require("km_app")
            for _,old in ipairs({false,true}) do
                local f={sort="random",descending=true,unread=old,in_progress=false}
                local cfg={comic_degray=false,library_source="legacy",library_filters=f,
                    komga_source_id="123",comic_ahead_two=false,other=7}
                assert(A.migrateConfig(cfg) and not A.migrateConfig(cfg))
                assert(cfg.comic_degray==nil and cfg.library_source==nil and f.unread==nil)
                assert(cfg.other==7 and cfg.komga_source_id=="123" and cfg.comic_ahead_two==false)
                assert(f.sort=="random" and f.descending and f.in_progress==old)
                assert((f.unread_only==true)==old)
            end
        ''')

    def test_komga_filter_query_matches_extension_rules(self):
        C = self.lua.eval(b"require('km_catalog')")
        filters = self.lua.table_from({b'kind': b'books', b'collection': b'COL 1', b'search': '中文 + test'.encode(),
            b'unread_only': True, b'in_progress': True, b'read': True, b'sort': b'title', b'descending': True,
            b'library_id': self.lua.table_from([b'L1', b'L2']), b'status': self.lua.table_from([b'ONGOING', b'HIATUS']),
            b'genre': self.lua.table_from(['科幻'.encode()]), b'tag': self.lua.table_from([b'A&B']),
            b'publisher': self.lua.table_from([b'P1']), b'author': self.lua.table_from([
                self.lua.table_from({b'name': b'A, B', b'role': b'writer'}),
                self.lua.table_from({b'name': b'C', b'role': b'penciller'})])})
        path, kind = C.path(filters, 3)
        u = urllib.parse.urlsplit(path.decode())
        q = urllib.parse.parse_qs(u.query)
        self.assertEqual(kind, b'series')
        self.assertEqual(u.path, '/api/v1/collections/COL%201/series')
        self.assertEqual(q['page'], ['2'])
        self.assertEqual(q['size'], ['6'])
        self.assertEqual(q['read_status'], ['UNREAD', 'IN_PROGRESS', 'READ'])
        self.assertEqual(q['library_id'], ['L1,L2'])
        self.assertEqual(q['status'], ['ONGOING,HIATUS'])
        self.assertEqual(q['search'], ['中文 + test'])
        self.assertEqual(q['author'], ['A, B,writer', 'C,penciller'])
        self.assertEqual(q['sort'], ['name,desc'])
        filters[b'collection'] = b''
        filters[b'kind'] = b'series'
        self.assertIn(b'metadata.titleSort', C.path(filters, 1)[0])
        filters[b'kind'] = b'readlists'
        self.assertIn(b'/readlists?', C.path(filters, 1)[0])

    def test_catalog_chapter_mapping_and_float32(self):
        _, template, _ = self.decode(backup())
        self.lua.globals()[b'template'] = template
        self.lua.execute('''
            local C=require('km_catalog')
            local P=require('km_proto')
            local item={kind='series',id='NEW',title='Fallback'}
            local dto={metadata={title='New series',summary='Summary',status='ENDED',totalBookCount=3,genres={'SF'},tags={'X'}},
                booksCount=2,booksMetadata={authors={{name='Writer',role='writer'},{name='Artist',role='penciller'}}}}
            local books={
                {id='B1',seriesTitle='New series',size='1 MiB',media={},metadata={number='1',numberSort=1,title='First',authors={}}},
                {id='SKIP',media={mediaProfile='EPUB',epubDivinaCompatible=false},metadata={}},
                {id='B2',seriesTitle='New series',size='2 MiB',media={},metadata={number='1.5',numberSort=1.5,title='Second',authors={{name='T',role='translator'}}}},
            }
            local m=C.build({},template,item,dto,books)
            assert(m.source==template.source and m.url=='https://old.example/api/v1/series/NEW')
            assert(m.favorite==false and #m.chapters==2)
            assert(P.get(m.fields,5)== 'Writer' and P.int(m.fields,8)==4)
            assert(m.chapters[1].name=='1.5 - Second (2 MiB)' and m.chapters[1].order==0)
            assert(m.chapters[2].order==1 and P.get(m.chapters[1].fields,3)=='T')
            assert(P.get(m.chapters[1].fields,9)==P.float32(1.5))
            item.kind='readlists';dto={name='Reading list'}
            m=C.build({},template,item,dto,books)
            assert(m.chapters[1].name=='New series 1.5 - Second (2 MiB)')
            assert(P.get(m.chapters[1].fields,9)==P.float32(2))
            assert(P.get(m.fields,5)==nil)
        '''.encode())
        encoded = self.P.float32(1.5)
        self.assertEqual(encoded, struct.pack('<f', 1.5))

    def test_random_library_full_session_unique_and_stable(self):
        self.lua.execute(b'''
            local calls=0
            package.loaded.km_catalog={browse=function(_,f,page,size)
                calls=calls+1
                assert(f.genre[1]=="SF" and f.collection=="A")
                local items={}
                for i=(page-1)*size+1,math.min(page*size,1116) do
                    local k=f.sort=="random" and (i*17)%1116+1 or i
                    items[#items+1]={id=tostring(k)}
                end
                return {items=items,total=1116,pages=math.ceil(1116/size)}
            end}
            local cfg={library_view="covers"}
            local r=require("km_random").new(cfg,{sort="random",genre={"SF"},collection="A"})
            local seen,order={},{}
            for n=1,186 do
                if not r:page(n,6) then r:append(r:fetch(cfg,n*6)) end
                local page=r:page(n,6)
                assert(page.pages==186 and #page.items==6)
                for _,m in ipairs(page.items) do
                    assert(not seen[m.id]);seen[m.id]=true
                    order[#order+1]=m.id
                end
                if n==8 then assert(calls==1) end
            end
            assert(#order==1116 and calls<=25)
            for n=186,1,-1 do
                local p=r:page(n,6)
                for i,m in ipairs(p.items) do assert(m.id==order[(n-1)*6+i]) end
            end
            assert(r:page(2,50).items[1].id==order[51])
            assert(#r:page(23,50).items==16)
        ''')

    def test_random_library_offline_back_refresh_and_filter_change(self):
        self.lua.execute(b'''
            local requests,saves,online=0,0,true
            local cfg={komga_url="https://host",library_view="covers",library_filters={sort="random"}}
            package.loaded.km_app={config=cfg,saveConfig=function()saves=saves+1 end}
            package.loaded["ui/uimanager"]={}
            package.loaded["ui/trapper"]={wrap=function(_,f)f()end}
            package.loaded["ui/network/manager"]={runWhenConnected=function(_,f)assert(online);f()end,
                isConnected=function()return online end}
            local C=require("km_catalog")
            C.browse=function(_,filters,page,size)
                requests=requests+1
                local items={}
                for i=1,13 do items[i]={id=requests.."-"..i} end
                return {items=items,total=13,pages=1}
            end
            local state={owner={},filters=cfg.library_filters,worker=function(task)return task()end}
            local L=require("km_library")
            function state.owner:coverShelf(items,_,_,_,ctx) self.ctx=ctx end
            L.show(state,1)
            local first=state.result.items[1]
            online=false
            state.owner.ctx.on_page(2)
            state.owner.ctx.on_page(3)
            assert(#state.result.items==1)
            state.owner.ctx.on_page(1)
            assert(requests==1 and saves==1 and first==state.result.items[1])
            online=true
            state.owner.ctx.buttons[4].callback()
            assert(requests==2 and first~=state.result.items[1])
            state.filters.search="new"
            L.show(state,1)
            cfg.komga_user="other"
            L.show(state,1)
            assert(requests==4 and saves==3)
        ''')

    def test_cover_prefetch_promotion_and_cancellation(self):
        self.lua.execute(b'''
            local poll,started,done,killed,refresh=nil,0,{},0,0
            package.loaded["ui/uimanager"]={scheduleIn=function(_,dt,f) poll=f end}
            package.loaded["libs/libkoreader-lfs"]={attributes=function()return nil end}
            package.loaded["km_image"]={memory=function()return 180 end}
            package.loaded["ffi/util"]={
                runInSubProcess=function()started=started+1;return started end,
                terminateSubProcess=function(pid) killed=killed+1;done[pid]=true end,
                isSubProcessDone=function(pid)return done[pid] end}
            os.remove=function()end
            local c=require("km_covers")
            local a,b={},{}
            local list={{path="one"},{path="two"},{path="three"},{path="four"}}
            c.load(a,list,{},nil,true)
            assert(started==3)
            a.closed=true
            c.load(b,list,{},function()refresh=refresh+1 end,true)
            poll()
            assert(killed==0 and started==3)
            done[1],done[2],done[3]=true,true,true
            poll()
            assert(started==4 and refresh==0)
            done[4]=true;poll()
            assert(refresh==1)
            c.load(b,list,{},function()error("closed")end,true)
            b.closed=true;poll();poll()
            assert(killed==3 and started==7)
        ''')

    def test_library_ui_filters_and_view_modes(self):
        self.lua.execute('''
            local C={path=require("km_catalog").path}
            local requests={}
            function C.browse(config,filters,page)
                requests[#requests+1]=page
                return {items={{title='Book',key='k',chapters={}}},page=page,
                    pages=config.library_view=='covers' and 25 or 3,page_size=config.library_view=='covers' and 6 or 50}
            end
            function C.options() return {libraries={{id='L',name='Library'}},collections={{id='C',name='Collection'}},
                genres={'SF'},tags={'T'},publishers={'P'},authors={{name='W',role='writer'}}} end
            function C.sources() return {{manga={key='source',url='url'}}} end
            package.loaded.km_catalog=C
            package.loaded['ui/uimanager']={show=function() end,close=function() end}
            package.loaded['ui/network/manager']={runWhenConnected=function(_,fn) fn() end}
            package.loaded['ui/trapper']={wrap=function(_,fn) fn() end}
            local App={config={},shelf=nil}
            function App:reloadShelf() return self.shelf end
            function App:saveConfig() end
            package.loaded.km_app=App
            local owner={}
            function owner:menu(title,items) self.title,self.items=title,items end
            function owner:coverShelf(items,category,page,cached,context) self.context=context end
            local L=require('km_library')
            local function worker(fn) return fn() end
            L.open(owner,worker)
            assert(requests[1]==1 and #owner.items==5)
            owner.items[1].callback()
            assert(App.config.library_view=='covers' and owner.context.pages==25 and requests[#requests]==1)
            owner.context.on_page(2)
            assert(requests[#requests]==2 and owner.context.page==2)
            owner.context.on_list()
            assert(App.config.library_view=='list' and requests[#requests]==1)
            owner.items[#owner.items].callback()
            assert(requests[#requests]==2)
            owner.items[1].callback()
            assert(App.config.library_view=='covers' and owner.context.page==9)
            owner.context.buttons[3].callback()
            assert(owner.title:find('Komga') and #owner.items>=15)
            for _,item in ipairs(owner.items) do assert(item.text~='章节命名') end
            assert(type(L.chapterSettings)=='function')
            local function click(text)
                for _,item in ipairs(owner.items) do if item.text==text then item.callback();return end end
                error('missing item '..text)
            end
            assert(owner.items[1].text=='排序' and owner.items[2].text=='倒序')
            click('倒序');click('排序');click('随机')
            assert(owner.items[2].text=='✓ 倒序')
            click('排序');click('字母顺序')
            assert(owner.items[2].text=='✓ 倒序')
            click('未读')
            assert(App.config.library_filters.unread_only and not App.config.library_filters.in_progress)
            click('书库');click('Library');click('返回筛选')
            assert(App.config.library_filters.library_id[1]=='L')
            click('作者 · writer');click('W');click('返回筛选')
            assert(App.config.library_filters.author[1].role=='writer')
            click('应用筛选')
            assert(requests[#requests]==1)
        '''.encode())

    def test_catalog_local_read_then_add_publishes_progress(self):
        data = backup()
        shelf, old, _ = self.decode(data)
        new_fields = self.P.set(old[b'fields'], 2, 2, b'https://old.example/api/v1/series/NEW')
        new_fields = self.P.setint(new_fields, 100, 0)
        new_bytes = self.P.encode(self.lua.table_from([
            self.lua.table_from({b'id': 1, b'wire': 2, b'value': self.P.encode(new_fields)})]))
        _, candidate, c = self.decode(new_bytes)
        self.lua.globals()[b'shelf'] = shelf
        self.lua.globals()[b'candidate'] = candidate
        self.lua.globals()[b'remote_bytes'] = data
        self.lua.execute(b'''
            local files={}
            package.loaded.km_files={read=function(path) return files[path] end,write=function(path,bytes) files[path]=bytes end}
            local puts=0
            package.loaded.km_http={validateBase=function(v) return v end,webdavUrl=function() return 'https://dav/backup.proto' end,
                request=function(config,service,method,url,body,headers)
                    if method=='GET' then return remote_bytes,200,{etag='"etag"'} end
                    assert(headers['If-Match']=='"etag"')
                    puts=puts+1;remote_bytes=body;return '',204,{}
                end}
            package.loaded['ffi/util']={orderedPairs=pairs}
            package.loaded.dump=assert(loadfile('.reference/koreader-2026.07.2/frontend/dump.lua'))()
            local App=require('km_app')
            App.root='/data';App.config={komga_url='https://configured.example',komga_user='user'}
            App.state={pending={},positions={},local_progress={}};App.shelf=shelf
            files['/data/shelf.proto']=remote_bytes
            App.cache={hasPage=function() return true end,stopPrefetch=function() end}
            function App:saveState() end
            App:remember(candidate)
            local m,c=App:find(candidate.key,candidate.chapters[1].key)
            assert(m and c and m.favorite==false)
            App:record(m,c,6,20,'/cache')
            local k=require('km_sync').progressKey(m,c)
            assert(App.state.pending[k]==nil and App.state.local_progress[k].page==5)
            assert(App:addToShelf(m,1,function(fn) return fn() end))
            assert(puts==0 and App:find(m.key).favorite)
            App:sync(function(fn) return fn() end)
            m,c=App:find(m.key,c.key)
            assert(m.favorite and c.page==5 and c.version==4 and puts==1)
            assert(App.state.pending[k]==nil)
            App:record(m,c,7,20,'/cache')
            assert(App.state.pending[k].page==6 and App.state.pending[k].version==5)
            assert(#App:allMangas()==2)
            App.config.komga_user='different'
            local found=App:find('missing')
            assert(found==nil)
        ''')

    def test_library_browse_and_facets_use_expected_endpoints(self):
        self.lua.execute(b'''
            local calls={}
            local K={json=function(config,path)
                calls[#calls+1]=path
                if path:find('/series?') then return {content={{id='S1',metadata={title='Series'},unused=function() end}},totalPages=4} end
                if path:find('/collections?') then return {content={{id='C',name='Collection',unused=function() end}}} end
                if path=='/api/v1/libraries' then return {{id='L',name='Library',unused=function() end}} end
                if path=='/api/v1/authors' then return {{name='Writer',role='writer',unused=function() end}} end
                return {'Value'}
            end}
            package.loaded.km_komga=K
            package.loaded['socket.url']={parse=function() return {scheme='https',host='server'} end}
            local C=require('km_catalog')
            local result=C.browse({komga_url='https://server/prefix'},{},2)
            assert(result.page==2 and result.pages==4 and result.items[1].url=='https://server/prefix/api/v1/series/S1')
            assert(calls[1]:find('page=1') and calls[1]:find('size=50'))
            local facets=C.options({})
            assert(#calls==7 and facets.libraries[1].id=='L' and facets.authors[1].role=='writer')
            local buffer=require('string.buffer')
            assert(buffer.encode(result) and buffer.encode(facets))
            local a={source='a',title='A',url='https://other/api/v1/series/A'}
            local b={source='b',title='B',url='https://server/prefix/api/v1/series/B'}
            assert(C.template({komga_url='https://server/prefix'},{mangas={a,b}})==b)
            assert(C.template({komga_url='https://server/prefix'},{mangas={a}})==a)
            assert(C.template({komga_url='https://server/prefix'},nil)==nil)
        ''')

    def test_library_list_accepts_fifty_and_covers_keep_six(self):
        self.lua.execute(b'''
            local excess=false
            package.loaded.km_komga={json=function(_,path)
                local size=tonumber(path:match('[?&]size=(%d+)'))
                local content={}
                for i=1,size+(excess and 1 or 0) do content[i]={id='S'..i,name='Book '..i} end
                return {content=content,totalPages=10}
            end}
            package.loaded['socket.url']={parse=function() return {scheme='https',host='server'} end}
            local C=require('km_catalog')
            local config={komga_url='https://server',library_view='list'}
            local result=C.browse(config,{},2)
            assert(#result.items==50 and result.page_size==50 and result.page==2)
            config.library_view='covers'
            result=C.browse(config,{},2)
            assert(#result.items==6 and result.page_size==6)
            excess=true
            assert(not pcall(C.browse,config,{},1))
        ''')

    def test_manual_source_selection_preserves_full_int64(self):
        self.lua.execute(b'''
            local C=require('km_catalog')
            local P=require('km_proto')
            local function raw(bytes) return string.char(unpack(bytes)) end
            local high=raw({255,255,255,255,255,255,255,255,127})
            local negative=raw({255,255,255,255,255,255,255,255,255,1})
            assert(C.sourceId(high)=='9223372036854775807')
            assert(C.sourceId(negative)=='-1')
            local m={source=high,title='Phone comic',url='https://server/api/v1/series/S1'}
            local shelf={mangas={m}}
            local config={komga_source_id='9223372036854775807',komga_url='https://server'}
            assert(C.template(config,shelf)==m)
            assert(C.template({komga_source_id='123'},shelf)==nil)
            assert(C.template(config,nil)==nil)
            package.loaded['ui/uimanager']={show=function() end,close=function() end}
            package.loaded['ui/network/manager']={}
            package.loaded['ui/trapper']={}
            package.loaded['ui/widget/infomessage']={new=function(_,v) return v end}
            local App={config={}}
            function App:reloadShelf() return shelf end
            function App:saveConfig() self.saved=true end
            package.loaded.km_app=App
            local owner={menu=function(self,title,items) self.items=items end}
            local L=require('km_library')
            L.sourceSettings(owner)
            assert(#owner.items==3 and owner.items[3].text:find('9223372036854775807'))
            owner.items[3].callback()
            assert(App.saved and App.config.komga_source_id=='9223372036854775807')
            assert(C.template(App.config,shelf)==m)
            owner.items[1].callback()
            assert(App.config.komga_source_id==nil)
            local input,dialog
            package.loaded['ui/widget/inputdialog']={new=function(_,v)
                dialog=v
                v.getInputText=function() return input end
                v.onShowKeyboard=function() end
                return v
            end}
            owner.items[2].callback()
            input=''
            dialog.buttons[1][2].callback()
            assert(App.config.komga_source_id==nil)
            input='123'
            dialog.buttons[1][2].callback()
            assert(App.config.komga_source_id=='123')
            input=' 9223372036854775807 '
            dialog.buttons[1][2].callback()
            assert(App.config.komga_source_id=='9223372036854775807')
        ''')

    for name, fn in list(locals().items()):
        if name.startswith('test_'):
            setattr(Checks, name, fn)
