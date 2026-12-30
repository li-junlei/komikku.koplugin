-- Transport only. Never use the alias as a catalog, progress or cache key.
local L={}
local status="/tmp/komikku-route"

function L.parse(s)
    local host,port,path=s:match("^http://([%d.]+):(%d+)(.*)$")
    assert(host and tonumber(port)>0 and tonumber(port)<=65535
        and (path=="" or path:match("^/[%w_/-]*$")),"请输入 http://私有IPv4地址:端口，可带路径")
    local a,b,c,d=host:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    assert(a and host==string.format("%d.%d.%d.%d",a,b,c,d)
        and tonumber(b)<256 and tonumber(c)<256 and tonumber(d)<256
        and (a=="10" or a=="192" and b=="168" or a=="172" and tonumber(b)>=16 and tonumber(b)<=31),
        "仅支持私有局域网 IPv4 地址")
    return host,tonumber(port),(s:gsub("/+$",""))
end

local function network()
    local f=io.popen("wpa_cli -i wlan0 status 2>/dev/null","r")
    if not f then return end
    local data=f:read("*a")
    f:close()
    return ("\n"..data):match("\nssid=([^\r\n]+)")
end

local function fingerprint(host)
    local arp=assert(io.open("/proc/net/arp","r"))
    local mac
    for line in arp:lines() do
        local addr,id=line:match("^(%S+)%s+%S+%s+0x2%s+([%x:]+)%s+%S+%s+wlan0%s*$")
        if addr==host then mac=id end
    end
    arp:close()
    local ssid=network()
    assert(mac and ssid and mac~="00:00:00:00:00:00","请连接家庭 Wi-Fi，确认 NAS 在同一局域网")
    return require("ffi/sha2").sha256(ssid.."\0"..mac)
end

function L.reset() os.remove(status) end
function L.last()
    local f=io.open(status,"r")
    if not f then return end
    local mode,stamp=f:read("*l","*n")
    f:close()
    if stamp and os.time()>=stamp and os.time()-stamp<300 then return mode end
end
local function mark(mode)
    if L.last()==mode then return end
    local f=io.open(status,"w")
    if f then f:write(mode,"\n",os.time());f:close() end
end

local function connect(base,pin)
    local host,port=L.parse(base)
    local s=assert(require("socket").tcp())
    local ok,id=pcall(function()
        s:settimeout(.8)
        assert(s:connect(host,port),"无法连接局域网地址")
        local current=fingerprint(host)
        assert(not pin or pin==current,"家庭网络或 NAS 已变化")
        return current
    end)
    if not ok then s:close();error(id) end
    return s,id
end

function L.bind(base)
    local s,id=connect(base)
    s:close()
    return id
end

function L.route(config,address,request,...)
    local base=config.komga_url:gsub("/+$","")
    local suffix=address:sub(#base+1)
    if address:sub(1,#base)~=base or not suffix:match("^/api/v1/") or L.last()=="remote"
        or require("socket.http").PROXY then return end
    local alias=config.komga_lan_url
    local ok,s=pcall(connect,alias,config.komga_lan_pin)
    if ok then
        local success,value,code,headers=pcall(request,alias..suffix,s,...)
        s:close()
        if success and code==200 then mark("lan");return value,code,headers end
    end
    mark("remote")
end

function L.test(config,alias,bind)
    local K=require("km_komga")
    local clock=require("socket").gettime
    local cfg={}
    for k,v in pairs(config) do cfg[k]=v end
    cfg.komga_lan_enabled=false
    local t=clock()
    local remote=K.json(cfg,"/api/v1/libraries")
    local ms=math.floor((clock()-t)*1000)
    t=clock()
    cfg.komga_lan_url=alias
    cfg.komga_lan_pin=bind and L.bind(alias) or assert(config.komga_lan_pin)
    cfg.komga_lan_enabled=true
    L.reset()
    local localList=K.json(cfg,"/api/v1/libraries")
    assert(L.last()=="lan","域名连接成功，局域网不可用或设备身份不匹配")
    local ids={}
    for _,v in ipairs(remote) do ids[v.id]=true end
    assert(#remote>0 and #remote==#localList,"内外网书库不一致或为空")
    for _,v in ipairs(localList) do
        assert(ids[v.id],"内外网书库不一致")
        ids[v.id]=nil
    end
    return {pin=cfg.komga_lan_pin,remote=ms,lan=math.floor((clock()-t)*1000)}
end

function L.menu(owner,worker)
    local app=require("km_app")
    local c=app.config
    local ui=require("ui/uimanager")
    local function show(text) ui:show(require("ui/widget/infomessage"):new{text=text}) end
    local function test(alias,bind)
        local base,user=c.komga_url,c.komga_user
        require("ui/trapper"):wrap(function()
            local r=worker(function()return L.test(c,alias,bind)end,"正在测试域名与局域网…")
            if not r or base~=c.komga_url or user~=c.komga_user then return end
            if bind then
                c.komga_lan_url,c.komga_lan_pin,c.komga_lan_enabled=alias,r.pin,true
                app:saveConfig()
            end
            show(string.format("书库一致 · 域名 %d ms · 局域网 %d ms",r.remote,r.lan))
        end)
    end
    local function edit()
        local dialog
        dialog=require("ui/widget/inputdialog"):new{
            title="绑定当前 Wi-Fi 与 NAS",input=c.komga_lan_url or "",input_hint="http://私有IP:端口",
            buttons={{
                {text="取消",callback=function()ui:close(dialog)end},
                {text="测试并绑定",callback=function()
                    local ok,_,_,alias=pcall(L.parse,dialog:getInputText():match("^%s*(.-)%s*$"))
                    if not ok then show("请填写 http://私有IPv4地址:端口");return end
                    ui:close(dialog)
                    ui:show(require("ui/widget/confirmbox"):new{
                        text="仅在可信家庭网络使用。HTTP 会明文发送账号密码及内容，网络和网卡匹配不能防止冒充。确认该地址属于自己的 NAS？\n"..alias,
                        ok_callback=function()test(alias,true)end})
                end},
            }}}
        ui:show(dialog);dialog:onShowKeyboard()
    end
    local active=c.komga_lan_enabled
    local last=active and L.last()
    owner:menu("Komga 局域网",{
        {text="局域网别名",mandatory=c.komga_lan_url or "未绑定",callback=edit},
        {text=(active and "☑ " or "☐ ").."自动优先使用局域网",callback=function()
            if not c.komga_lan_pin then edit();return end
            c.komga_lan_enabled=not active;L.reset();app:saveConfig();ui:close(app.menus[#app.menus]);L.menu(owner,worker)
        end},
        {text="最近连接",mandatory=last=="lan" and "局域网" or (not active or last=="remote") and "域名" or "待检测",select_enabled=false},
        {text="测试连接",select_enabled=c.komga_lan_pin~=nil,callback=function()test(c.komga_lan_url,false)end},
        {text="解除绑定",select_enabled=c.komga_lan_pin~=nil,callback=function()
            c.komga_lan_url,c.komga_lan_pin,c.komga_lan_enabled=nil,nil,nil
            L.reset();app:saveConfig();ui:close(app.menus[#app.menus]);L.menu(owner,worker)
        end},
    })
end

return L
