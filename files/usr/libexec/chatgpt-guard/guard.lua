-- SPDX-License-Identifier: GPL-3.0-or-later
-- ChatGPT Guard. Invariants: own one inet table. Only the separate, explicit
-- PassWall save action may write the optional domain rule. Never read sessions.
local nx, fs, json = require "nixio", require "nixio.fs", require "luci.jsonc"
local uci = require("uci").cursor()
local cmd = arg[1] or "status"
local version = "1.1.0"
local here=assert(arg[0]:match("^(.*)/guard%.lua$")).."/"
local dash=dofile(here.."dashboard.lua")
local data = (arg[0]:match("^(.*)/usr/libexec/chatgpt%-guard/guard%.lua$") or "") .. "/usr/share/chatgpt-guard/"
local run, db = "/tmp/chatgpt-guard/", "/etc/chatgpt-guard/"
local tbl, config = "inet chatgpt_guard", "chatgpt_guard"
local canary = { [4]="192.0.2.84", [6]="2001:db8::84" }
local core = { "chatgpt.com", "auth.openai.com", "api.openai.com", "ws.chatgpt.com" }
local function read(path) return fs.readfile(path) or "" end
local function write(path, body)
    local tmp = path .. "." .. nx.getpid()
    assert(fs.writefile(tmp,body))
    assert(os.rename(tmp,path))
end
local function loadjson(path)
    local ok, r = pcall(json.parse,read(path))
    return ok and type(r)=="table" and r or {}
end
local function save(path,t) write(path,json.stringify(t).."\n") end
local function capture(s)
    local f=assert(io.popen(s.." 2>/dev/null"))
    local out=f:read("*a")
    f:close()
    return out
end
local function ok(s) return os.execute(s.." >/dev/null 2>&1")==0 end
local function stamp() return tonumber(read("/proc/uptime"):match("^%d+")) or 0 end
local function event(msg)
    local lines={}
    for line in read(run.."events"):gmatch("[^\n]+") do lines[#lines+1]=line end
    while #lines>=30 do table.remove(lines,1) end
    lines[#lines+1]=os.date("%m-%d %H:%M:%S ")..msg
    write(run.."events",table.concat(lines,"\n").."\n")
end
local function opt(k) return uci:get(config,"main",k) end
local function enabled() return opt("enabled")~="0" end
local function pw()
    if not ok("nft -t list table inet passwall") then return false end
    -- pidof alone can match a short-lived statistics client after shutdown.
    for pid in capture("pidof xray sing-box"):gmatch("%d+") do
        local line=read("/proc/"..pid.."/cmdline")
        if line:find("/etc/passwall/",1,true) and line:find("\0run\0",1,true) then return true end
    end
    return false
end
-- Hysteria 2 runs as a native client, not an Xray/sing-box "run" worker.
-- Only recognize PassWall's default client; a server or a SOCKS-only
-- auxiliary client must not be treated as the global transparent proxy.
local function passwall_hy2_running()
    local global
    uci:foreach("passwall","global",function(section) global=global or section end)
    if not global or global.enabled~="1" or not ok("nft -t list table inet passwall") then return false end
    local root="/tmp/etc/passwall/"
    for pid in capture("pidof hysteria"):gmatch("%d+") do
        local args={}
        for item in read("/proc/"..pid.."/cmdline"):gmatch("([^%z]*)%z") do
            args[#args+1]=item
        end
        if args[1]==root.."bin/hysteria" and (args[2]=="-c" or args[2]=="--config")
            and args[3]==root.."acl/default/global.json" and args[4]=="client" then return true end
    end
    return false
end
local function setting(name,default,low,high)
    local x=tonumber(opt(name))
    return x and x>=low and x<=high and math.floor(x) or default
end
local function sorted(s)
    local a={}; for v in pairs(s) do a[#a+1]=v end
    table.sort(a); return a
end
local function size(s)
    local i=0; for _ in pairs(s) do i=i+1 end; return i
end

-- Individual numeric hosts only. Avoid shell parsing of configuration and exclude
-- local, carrier NAT, multicast and special-use destinations from DNS additions.
local function addr(raw)
    if type(raw)~="string" or #raw>45 then return end
    local a,b,c,d=raw:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if a then
        a,b,c,d=tonumber(a),tonumber(b),tonumber(c),tonumber(d)
        if a==0 or a>=224 or b>255 or c>255 or d>255 or a==10 or a==127 or
           (a==100 and b>=64 and b<=127) or (a==169 and b==254) or
           (a==172 and b>=16 and b<=31) or (a==192 and b==168) or
           (a==198 and (b==18 or b==19)) then return end
        local ip=table.concat({a,b,c,d},".")
        if raw==ip then return ip,4 end
    elseif raw:match("^[23]%x%x%x:[%x:]+$") then
        local parsed=nx.getaddrinfo(raw,"inet6")
        if parsed and parsed[1] and parsed[1].address then return parsed[1].address,6 end
    end
end

local names, seed = {}, {}
local function targets()
    for line in read(data.."targets.txt"):gmatch("[^\n]+") do
        if line:sub(1,1)~="#" then
            local host,tail=line:match("^([a-z0-9.-]+)(.*)$")
            assert(host and host:match("^[a-z]") and host:find(".",1,true),"invalid hostname")
            names[#names+1]=host
            seed[host]={}
            for raw in tail:gmatch("%S+") do
                local ip=assert(addr(raw),"invalid seed")
                seed[host][ip]=true
            end
        end
    end
    for _,h in ipairs(core) do assert(seed[h] and next(seed[h]),"missing core address") end
end

-- Lookups use the router's active resolver, never a fixed outside resolver.
-- Resolve outside the firewall lock. Each worker owns its output file.
local function resolve()
    assert(enabled() and pw(),"需要 PassWall 规则和代理进程，已有地址保持不变")
    local workers, token={}, tostring(nx.getpid())
    for i=1,4 do
        local path=run.."resolve."..token.."."..i
        local pid=assert(nx.fork())
        if pid==0 then
            local results={}
            for j=i,#names,4 do
                if not pw() then break end
                local h=names[j]
                local ips={}
                for _,a in ipairs(nx.getaddrinfo(h) or {}) do
                    local ip=addr(a.address)
                    if ip then ips[ip]=true end
                end
                if next(ips) and size(ips)<=32 then results[h]=sorted(ips) end
            end
            save(path,results)
            os.exit(0)
        end
        workers[pid]=path
    end
    local fresh={}
    for pid,path in pairs(workers) do
        nx.waitpid(pid)
        for h,ips in pairs(loadjson(path)) do fresh[h]=ips end
        os.remove(path)
    end
    assert(pw(),"代理发生变化，未采用解析结果")
    save(run.."pending.json",{answers=fresh,uptime=stamp()})
end

local function merge(cache)
    local pending=loadjson(run.."pending.json")
    os.remove(run.."pending.json")
    assert(enabled() and pw() and pending.uptime and stamp()-pending.uptime<60,"解析结果已失效")
    local answers=pending.answers or {}
    local report={time=os.time(),count=0,missing={},answers=answers}
    for _,h in ipairs(core) do
        if not answers[h] then report.missing[#report.missing+1]=h end
    end
    local now=os.time()
    cache.hosts=cache.hosts or {}
    for _,h in ipairs(names) do
        local ips=answers[h]
        if ips and #ips>0 then
            report.count=report.count+1
            local old=cache.hosts[h] or {}
            local carry={}
            for k,t in pairs(old) do
                if addr(k) and type(t)=="number" and now-t<setting("retain_hours",72,6,336)*3600 then carry[k]=t end
            end
            for _,ip in ipairs(ips) do carry[assert(addr(ip))]=now end
            if size(carry)<=128 then cache.hosts[h]=carry end
        end
        -- Missing answers never expire the last known-good set for that host.
    end
    save(run.."dns.json",report)
    if #report.missing>0 then event("核心地址解析不完整，已保留旧地址") end
    assert(report.count>0,"地址更新失败，继续沿用上次地址")
    return report
end

local ignored=0
local function build(cache)
    local sets={web4={},web6={},voice4={}}
    local function put(raw)
        local ip,fam=addr(raw)
        assert(ip,"invalid IP address")
        sets["web"..fam][ip]=true
    end
    for _,h in ipairs(names) do
        for ip in pairs(seed[h]) do put(ip) end
        for ip in pairs((cache.hosts or {})[h] or {}) do put(ip) end
    end
    local extra=opt("extra") or {}
    if type(extra)=="string" then extra={extra} end
    for i,ip in ipairs(extra) do
        if i<=128 and addr(ip) then put(ip) else ignored=ignored+1 end
    end
    put(canary[4]); put(canary[6])
    if opt("voice")~="0" then
        for line in read(data.."voice4.txt"):gmatch("[^\n]+") do
            if line:sub(1,1)~="#" then
                local ip,fam=addr(line)
                assert(ip and fam==4,"invalid voice address")
                sets.voice4[ip]=true
            end
        end
        assert(next(sets.voice4),"voice list missing")
    end
    return sets
end

local function pwmark()
    local mark=read("/usr/share/passwall/nftables.sh"):match('FWMARK="(0x%x+)"')
    return mark and #mark<=10 and tonumber(mark)~=0 and mark or "0x50535731"
end
local function mode() return tostring(enabled())..":"..pwmark() end
local function rules(sets,expires)
    local mark=pwmark()
    local t={"table "..tbl, "delete table "..tbl, "table "..tbl.." {"}
    local function add(s) t[#t+1]=s end
    for _,name in ipairs({"fwd4","fwd6","out4","out6","audit4","audit6","test4","test6"}) do
        add(" counter "..name.." { }")
    end
    for _,name in ipairs({"web4","web6","voice4","learn4","learn6"}) do
        local opts,elems="",{}
        if name:match("^learn") then
            opts=" flags timeout; timeout 3d; size 4096;"
            for _,ip in ipairs(sorted((expires or {})[name] or {})) do
                local remain=math.min(259200,math.floor(expires[name][ip]-os.time()))
                if remain>0 then elems[#elems+1]=ip.." timeout "..remain.."s" end
            end
        else elems=sorted(sets[name]) end
        local body=#elems>0 and (" elements = { "..table.concat(elems,", ").." }") or ""
        add(" set "..name.." { type ipv"..name:sub(-1).."_addr;"..opts..body.." }")
    end
    if enabled() then
        add(" chain deny {")
        add("  meta l4proto tcp reject with tcp reset")
        add("  reject with icmpx admin-prohibited")
        add(" }")
        for _,c in ipairs({{"fwd","forward","-21"},{"out","output","11"},{"audit","postrouting","1"}}) do
            local key,hook,prio=unpack(c)
            local verdict=key=="audit" and "drop" or "jump deny"
            add(" chain guard_"..hook.." {")
            add("  type filter hook "..hook.." priority "..prio.."; policy accept;")
            if key~="fwd" then add('  oifname "lo" return') end
            if key=="out" then add("  meta mark "..mark.." return") end
            add("  meta l4proto udp udp dport 3478 ip daddr @voice4 counter name "..key.."4 "..verdict)
            add("  meta l4proto tcp tcp dport 443 ip daddr @voice4 counter name "..key.."4 "..verdict)
            add("  meta l4proto { tcp, udp } th dport { 80, 443 } jump web_"..key)
            add(" }")
            add(" chain web_"..key.." {")
            for _,fam in ipairs({4,6}) do
                local field=(fam==4 and "ip" or "ip6").." daddr "
                if key=="out" then
                    add("  "..field..canary[fam].." "..field.."@web"..fam.." counter name test"..fam.." "..verdict)
                end
                add("  "..field.."@web"..fam.." counter name "..key..fam.." "..verdict)
            end
            add("  ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 198.18.0.0/15, 224.0.0.0/3 } return")
            add("  ip daddr @learn4 counter name "..key.."4 "..verdict)
            add("  ip6 daddr 2000::/3 ip6 daddr @learn6 counter name "..key.."6 "..verdict)
            add(" }")
        end
    end
    add("}")
    return table.concat(t,"\n").."\n"
end

-- Compare structure separately from membership, ignoring counters and the
-- changing expiration time of dnsmasq entries.
local function shape() return capture("nft -st list table "..tbl) end
local function inspect()
    local raw=capture("nft -j list table "..tbl)
    local view=raw~="" and json.parse(raw) or {}
    local live,counts,expires={},{},{learn4={},learn6={}}
    for _,item in ipairs(view.nftables or {}) do
        local o=item.set
        if o then
            local values={}
            for _,e in ipairs(o.elem or {}) do
                local v=type(e)=="string" and e or type(e)=="table" and e.elem and e.elem.val
                if v then
                    values[#values+1]=v
                    if expires[o.name] and type(e)=="table" and e.elem and tonumber(e.elem.expires) then
                        expires[o.name][v]=os.time()+tonumber(e.elem.expires)
                    end
                end
            end
            table.sort(values)
            live[o.name]=values
        elseif item.counter then counts[item.counter.name]=item.counter.packets end
    end
    return live,counts,expires
end

-- A dnsmasq cache hit need not re-add an IP after a firewall reload. Remember
-- only destination addresses and expiry, never questions, devices or sessions.
local function checkpoint(expires)
    local snapshot=loadjson(run.."learn.json")
    if not snapshot.learn4 then snapshot=loadjson(db.."learn.json") end
    local now,missing=os.time(),{}
    local total=0
    for _,name in ipairs({"learn4","learn6"}) do
        for raw,ts in pairs(snapshot[name] or {}) do
            local ip,fam=addr(raw)
            if ip and fam==tonumber(name:sub(-1)) and type(ts)=="number" and ts>now+2
                and not expires[name][ip] and size(expires[name])<4096 then
                local ttl=math.min(259200,math.floor(ts-now))
                expires[name][ip]=now+ttl
                missing[#missing+1]="add element "..tbl.." "..name.." { "..ip.." timeout "..ttl.."s }"
            end
        end
        total=total+size(expires[name])
    end
    local last=tonumber(snapshot.saved) or 0
    expires.saved=last
    if total>0 or snapshot.learn4 then
        if now-last>=21600 or cmd=="persist" or
           (next(expires.learn6) and not next(snapshot.learn6 or {})) or
           (next(expires.learn4) and not next(snapshot.learn4 or {})) then
            expires.saved=now
            save(db.."learn.json",expires)
        end
        save(run.."learn.json",expires)
    end
    return missing
end
local function equal(sets,live)
    for name,s in pairs(sets) do
        if not live[name] or table.concat(sorted(s),",")~=table.concat(live[name],",") then return false end
    end
    return true
end

local function valid(sets,live,current)
    return current~="" and current==read(run.."shape") and
        read(run.."mode")==mode() and equal(sets,live)
end
local function sync(sets,force)
    local live,counts,expires=inspect()
    if counts.fwd4 then dash.snapshot(counts,loadjson(run.."base"),save) end
    local current=shape()
    local recover=checkpoint(expires)
    if not force and valid(sets,live,current) and #recover==0 then return false end
    local full=rules(sets,expires)
    local batch=full
    local changed=force or current=="" or current~=read(run.."shape") or read(run.."mode")~=mode()
    if not changed then
        local lines=recover
        for name,s in pairs(sets) do
            if not live[name] or table.concat(sorted(s),",")~=table.concat(live[name],",") then
                lines[#lines+1]="flush set "..tbl.." "..name
                if next(s) then lines[#lines+1]="add element "..tbl.." "..name.." { "..table.concat(sorted(s),", ").." }" end
            end
        end
        batch=table.concat(lines,"\n").."\n"
    end
    write(run.."batch.nft",batch)
    assert(os.execute("nft -f "..run.."batch.nft")==0,"nft failed; previous transaction retained")
    local actual=shape()
    assert(actual~="" and equal(sets,inspect()),"nft verification failed")
    if enabled() then
        for _,hook in ipairs({"forward","output","postrouting"}) do
            assert(actual:find("hook "..hook.." ",1,true),"hook missing")
        end
    end
    if changed then
        local base=loadjson(run.."base")
        for k,v in pairs(counts) do base[k]=(base[k] or 0)+v end
        save(run.."base",base)
        os.remove(run.."probe")
        if not enabled() then os.remove(run.."trace") end
    end
    write(run.."shape",actual)
    write(run.."mode",mode())
    write(run.."last.nft",full)
    event(not enabled() and "已停用拦截" or (changed and "已加载独立防火墙规则" or "已原子更新地址集合"))
    return true
end

local function probe()
    local res={time=os.time(),uptime=stamp(),ok=true}
    local gid=tonumber(read("/usr/share/passwall/utils.sh"):match("DIRECT_GID=(%d+)")) or 9911
    local _,before=inspect()
    for _,fam in ipairs({4,6}) do
        local key="v"..fam
        if capture("ip -"..fam.." route show default")=="" then res[key]="skip"
        else
            local pid=assert(nx.fork())
            if pid==0 then
                assert(nx.setgid(gid))
                local sock=assert(nx.socket(fam==4 and "inet" or "inet6","stream"))
                sock:setopt("socket","sndtimeo",2)
                sock:connect(canary[fam],443)
                sock:close()
                os.exit(0)
            end
            nx.waitpid(pid)
            local _,after=inspect()
            local k="test"..fam
            local hit=before[k] and after[k] and after[k]>before[k]
            res[key]=hit and "pass" or "fail"
            if not hit then res.ok=false end
        end
    end
    if res.v4=="skip" and res.v6=="skip" then res.ok=false end
    save(run.."probe",res)
    return res
end

local function pendingDNS()
    local old=read(run.."dns.preexisting")
    for pid in old:gmatch("%d+") do
        if read("/proc/"..pid.."/comm"):match("^dnsmasq") then return true end
    end
    return false
end
local function status(sets,cache)
    local live,n=inspect()
    local base=loadjson(run.."base")
    for k,v in pairs(n) do n[k]=v+(base[k] or 0) end
    local dns=loadjson(run.."dns.json")
    local test=loadjson(run.."probe")
    local current=shape()
    local st={version=version,enabled=enabled(),proxy=pw(),rules=valid(sets,live,current),
        dnsPending=pendingDNS(),ignored=ignored,probe=test,dns=dns,counts=n,now=os.time(),events=read(run.."events"),
        hosts={},web4=size(sets.web4)-1,web6=size(sets.web6)-1,voice=size(sets.voice4),
        learned4=#(live.learn4 or {}),learned6=#(live.learn6 or {}),
        dnsIntegration=read("/etc/dnsmasq.conf"):find(read(data.."dnsmasq.line"),1,true)~=nil,
        refresh=setting("refresh_minutes",30,5,1440),retention=setting("retain_hours",72,6,336)}
    for _,h in ipairs(names) do
        local ips={}
        for ip in pairs(seed[h]) do ips[ip]=true end
        for ip in pairs((cache.hosts or {})[h] or {}) do ips[ip]=true end
        st.hosts[#st.hosts+1]={name=h,ips=sorted(ips),current=(dns.answers or {})[h]}
    end
    st.ok=st.enabled and st.rules and test.ok==true and stamp()-(test.uptime or 0)<180 and
        ((n.audit4 or 0)+(n.audit6 or 0)==0)
    if cmd=="status" then
        local extra=opt("extra") or {}
        if type(extra)=="string" then extra={extra} end
        st=dash.decorate(st,current,equal(sets,live),stamp(),extra)
        if not st.proxy and passwall_hy2_running() then
            -- Display only: keep Xray-only exit checks and node actions gated.
            st.passwall.running=true
            st.passwall.backend="hysteria2"
            st.passwall.effective_name="Hysteria 2（运行中）"
            st.passwall.route_note="PassWall 默认客户端"
            st.trace={skip=true,error="此客户端不参与页面出口检测"}
        end
        return st
    end
    return st
end

local function main()
    if cmd=="version" then return {version=version} end
    targets()
    if cmd=="resolve" then resolve(); return end
    local cache=loadjson(run.."cache.json")
    if not cache.hosts then cache=loadjson(db.."cache.json") end
    local report
    if cmd=="merge" then report=merge(cache) end
    if cmd=="persist" then
        local _,_,exp=inspect()
        checkpoint(exp)
        return
    end
    local sets=build(cache)
    if cmd=="dry-run" then
        local path=run.."preview."..nx.getpid()
        write(path,rules(sets))
        local success=os.execute("nft -c -f "..path)==0
        os.remove(path)
        assert(success,"invalid nft rules")
        return {ok=true,web4=size(sets.web4)-1,web6=size(sets.web6)-1,voice=size(sets.voice4)}
    end
    if cmd=="status" then return status(sets,cache) end
    if cmd=="trace" or cmd=="trace-auto" then return dash.trace(status(sets,cache),cmd=="trace-auto",save,addr) end
    if cmd=="passwall-apply" or cmd=="passwall-restart" then
        local st=status(sets,cache)
        assert(st.ok and st.proxy,"保护或代理未就绪，不能切换节点")
        assert(not fs.access(run.."pending"),"请先确认安装")
        return dofile(here.."node.lua")(dash,cmd,arg[2],arg[3],event)
    end
    if cmd=="enable" or cmd=="disable" then
        assert(ok("test -z \"$(uci -q changes chatgpt_guard)\""),"存在未提交配置，先保存或撤销")
        assert(uci:set(config,"main","enabled",cmd=="enable" and "1" or "0"))
        assert(uci:commit(config))
        uci:load(config)
    end
    if cmd=="reset" then
        for _,key in ipairs({"fwd4","out4","audit4","fwd6","out6","audit6"}) do
            assert(ok("nft reset counter "..tbl.." "..key),"计数器重置失败")
        end
        os.remove(run.."base")
        dash.reset(save)
        event("已重置统计")
        return {ok=true}
    end
    local changed=sync(sets,cmd=="repair" or cmd=="apply")
    if report then
        save(run.."cache.json",cache)
        local old=loadjson(db.."cache.json")
        if changed or not old.saved or os.time()-old.saved>=21600 then
            cache.saved=os.time()
            save(db.."cache.json",cache)
        end
        return {ok=true,count=report.count,missing=report.missing}
    end
    if cmd=="apply" or not enabled() then return {ok=true,enabled=enabled()} end
    local last=loadjson(run.."probe")
    if cmd~="tick" or not last.ok or not last.uptime or stamp()-last.uptime>=60 or changed then last=probe() end
    if cmd=="tick" then return end
    return status(sets,cache)
end
local success,result=pcall(main)
if not success then
    print(json.stringify({ok=false,error=tostring(result)}))
    os.exit(1)
end
if result then print(json.stringify(result)) end
