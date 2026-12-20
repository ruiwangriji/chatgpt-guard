-- SPDX-License-Identifier: GPL-3.0-or-later
-- LuCI data. No user traffic, logread or connection-tracking access.
local fs,json=require "nixio.fs",require "luci.jsonc"
local u=require("uci").cursor()
local M={}
local R="/tmp/chatgpt-guard/"
local livePath="/tmp/etc/passwall/acl/default/global.json"
local rule,label="ChatGPTGuard","ChatGPT（防直连插件）"
local function decode(s)
    local ok,v=pcall(json.parse,s or "")
    return ok and type(v)=="table" and v or {}
end
local function read(path) return decode(fs.readfile(path)) end
local function exec(s)
    local h=assert(io.popen(s.." 2>/dev/null"))
    local out=h:read("*a"); h:close()
    return out
end
local function number(n) return tonumber(n) or 0 end
local function nodeName(id)
    if not id then return end
    if id=="_direct" then return "直连" end
    if id=="_blackhole" then return "屏蔽" end
    return u:get("passwall",id,"remarks") or "未命名节点"
end
local function name(tag)
    if tag=="direct" then return "直连" end
    if tag=="blackhole" then return "屏蔽" end
    return (tag or ""):match("^[^:]+:(.+)$")
end
local function isMine(r)
    return (r.ruleTag or ""):sub(1,#label)==label
end
local function locate(cfg)
    local rules=(cfg.routing or {}).rules or {}
    local last=rules[#rules] or {}
    local def=not last.ip and not last.domains and not last.inboundTag and last.outboundTag or nil
    local mine,other
    for _,r in ipairs(rules) do
        if isMine(r) then mine=mine or r.outboundTag end
        if not r.inboundTag and not isMine(r) then
            for _,d in ipairs(r.domains or r.domain or {}) do
                if d=="domain:chatgpt.com" or d=="full:chatgpt.com" or d=="geosite:openai" or d=="chatgpt.com" then
                    other=other or r.outboundTag
                end
            end
        end
    end
    return mine,def,other
end
local function passwall(running)
    local p={running=running,installed=fs.access("/etc/init.d/passwall") and true or false,nodes={}}
    if not p.installed then return p end
    local g
    u:foreach("passwall","global",function(s) g=g or s end)
    local id=g and g.node
    if not id then return p end
    p.shunt=u:get("passwall",id,"protocol")=="_shunt"
    p.can_select=p.shunt and u:get("passwall",id,"type")=="Xray"
        and fs.access("/usr/lib/lua/luci/passwall/util_xray.lua") and fs.access("/usr/bin/xray") or false
    local def=p.shunt and (u:get("passwall",id,"default_node") or "_direct") or id
    p.default_node_name=nodeName(def)
    p.rule_present=u:get("passwall",rule)=="shunt_rules"
    if p.shunt and p.rule_present then p.chatgpt_node=u:get("passwall",id,rule) end
    p.pinned=p.chatgpt_node and p.chatgpt_node~="_default" or false
    local want=p.pinned and p.chatgpt_node or def
    if p.can_select then
        u:foreach("passwall","nodes",function(s)
            local sid=s[".name"] or ""
            if sid:match("^[%w_]+$") and s.type=="Xray" and s.remarks and s.protocol and s.protocol:sub(1,1)~="_" then
                p.nodes[#p.nodes+1]={id=sid,name=s.remarks}
            end
        end)
    end
    if not running then return p end
    local cfg=read(livePath)
    local mine,fall,external=locate(cfg)
    local route=mine or external or fall
    p.effective_name=name(route) or "未识别当前节点"
    p.route_note=mine and (mine==fall and "跟随默认节点" or "给 ChatGPT 单独指定")
        or (external and "按现有分流规则" or (p.shunt and "跟随默认节点" or "跟随全局节点"))
    if not name(route) then p.route_note="请在 PassWall 核对分流" end
    if route=="direct" or route=="blackhole" then
        p.alarm="PassWall 将 ChatGPT 设为"..name(route).."，已知地址的直连仍会被拦下"
    end
    if p.chatgpt_node and p.can_select then
        p.pending=not mine or (p.pinned and name(mine)~=nodeName(want)) or (not p.pinned and mine~=fall)
        if p.pending then p.may_restart=fs.readfile(R.."node-saved")==p.chatgpt_node end
        if p.pending then p.pending_note="已保存「"..nodeName(want).."」，PassWall 下次重启后生效" end
    end
    for _,ib in ipairs(cfg.inbounds or {}) do
        local port=number(ib.port)
        if ib.protocol=="socks" and ib.listen=="127.0.0.1" and (ib.settings or {}).auth=="noauth"
            and port>0 and port<65536 and math.floor(port)==port then
            p.local_socks=port; break
        end
    end
    p.epoch=fs.stat(livePath,"mtime")
    return p
end

-- Store only the difference in counters. The first interval can predate an upgrade.
local function intervals(n)
    return {lan=number(n.fwd4)+number(n.fwd6),own=number(n.out4)+number(n.out6),
        audit=number(n.audit4)+number(n.audit6)}
end
local function history(n)
    local old=read(R.."history")
    local now=intervals(n)
    local rows=old.rows or {}
    local entry={time=os.time(),earlier=not old.prev}
    local any=false
    for k,v in pairs(now) do
        entry[k]=math.max(0,v-number((old.prev or {})[k]))
        if entry[k]>0 then any=true end
    end
    if any then table.insert(rows,1,entry) end
    while #rows>30 do table.remove(rows) end
    local since=old.since or fs.stat(R.."shape","mtime") or os.time()
    return {prev=now,since=since,rows=rows},any or not old.prev
end
function M.snapshot(n,base,save)
    if not n.fwd4 then return end
    local t={}
    for k,v in pairs(n) do t[k]=v+number(base[k]) end
    local h,dirty=history(t)
    if dirty then save(R.."history",h) end
end
function M.reset(save)
    save(R.."history",{prev=intervals({}),since=os.time(),rows={}})
end

local function traceInfo(p)
    if not p.running then return {skip=true} end
    if not p.local_socks then return {skip=true,error="未发现本机 SOCKS 入口"} end
    if p.alarm then return {skip=true,error="分流不可用，未检测出口"} end
    local tr=read(R.."trace")
    if not p.epoch or tr.epoch~=p.epoch or tr.node~=p.effective_name or tr.port~=p.local_socks then return {} end
    return tr
end
local function due(t)
    return not t.skip and u:get("chatgpt_guard","main","trace")~="0"
        and (not t.time or os.time()<t.time or os.time()-t.time>=600)
end
function M.trace(st,auto,save,addr)
    local p=passwall(st.proxy)
    local prev=traceInfo(p)
    if not st.ok or not p.running or prev.skip or not p.epoch then
        return {ok=false,error=prev.error or "保护或代理不可用，已跳过检测"}
    end
    if auto and not due(prev) then return prev end
    -- Never fall back to direct. The only configurable argument is a validated
    -- loopback port from the active Xray config. Curl ignores user config files.
    local command="curl -q -fsS -4 --noproxy '' --proxy socks5h://127.0.0.1:"..p.local_socks..
        " --connect-timeout 6 --max-time 10 --max-filesize 4096 --proto '=https' https://chatgpt.com/cdn-cgi/trace"
    local v={}
    local out=exec(command.." 2>/dev/null && echo TRACE_OK")
    for k,val in out:gmatch("([a-z]+)=([^\r\n]+)") do v[k]=val end
    local ip=addr(v.ip)
    local t={time=os.time(),epoch=p.epoch,node=p.effective_name,port=p.local_socks,ok=false}
    if out:match("TRACE_OK%s*$") and ip and (v.loc or ""):match("^%u%u$") then
        t.ip=ip; t.loc=v.loc; t.colo=(v.colo or ""):match("^%u%u%u$"); t.ok=true
        if t.loc=="CN" then t.alarm="ChatGPT 检测到中国大陆出口，请核对节点" end
        local af=ip:find(":",1,true) and "6" or "4"
        for localip in exec("ip -o -"..af.." addr show scope global"):gmatch("inet6? ([%x:%.]+)/") do
            if localip==ip then t.alarm="出口与路由器本机公网地址一致，请核对分流" end
        end
    else t.error="未能通过代理确认出口" end
    if fs.stat(livePath,"mtime")~=p.epoch then return {ok=false,error="节点已变化，请重新检测"} end
    save(R.."trace",t)
    return t
end
function M.decorate(st,shape,setsOK,uptime,extra)
    local n=st.counts
    local p=passwall(st.proxy)
    st.passwall=p
    st.trace=traceInfo(p)
    st.trace_due=st.ok and due(st.trace)
    st.extra=extra
    st.time=st.now; st.tz=os.date("%z")
    local h=history(n)
    st.blocks=h.rows; st.counters_since=h.since
    st.checks={}; st.problems={}
    local function check(title,ok,detail,ts)
        st.checks[#st.checks+1]={name=title,ok=ok,detail=detail,time=ts}
        if ok==false then st.problems[#st.problems+1]=title.."未通过" end
    end
    local svc=decode(exec([[ubus call service list '{"name":"chatgpt-guard"}']]))
    local jobs=(svc["chatgpt-guard"] or {}).instances or {}
    local count=0
    for _,job in ipairs({"watch","monitor","refresh"}) do
        if (jobs[job] or {}).running then count=count+1 end
    end
    check("看护进程",count==3,count.."/3 运行中，负责复核、监听和刷新")
    local function hook(k) return shape:find("hook "..k.." ",1,true)~=nil end
    check("设备直连",hook("forward") and n.fwd4~=nil and n.fwd6~=nil,"转发时检查家里设备发出的连接")
    check("路由器直连",hook("output") and n.out4~=nil and n.out6~=nil,"检查路由器本机发出的连接")
    check("保护地址",setsOK and st.ignored==0,"核对内置地址、缓存地址、附加地址和语音清单")
    for _,fam in ipairs({"4","6"}) do
        local x=st.probe["v"..fam]
        local fresh=uptime-number(st.probe.uptime)<180 and st.probe.uptime~=nil
        local pass=fresh and x=="pass"
        local detail=not fresh and "等待最新探测结果" or (pass and "测试包已被拦下" or "未确认拦截")
        if fresh and x=="skip" then pass=nil; detail="没有对应的默认路由" end
        check("IPv"..fam.." 实测拦截",pass,detail,st.probe.time)
    end
    local audit=intervals(n).audit
    check("出网复核",hook("postrouting") and audit==0 and st.rules,
        audit>0 and ("最后一道规则拦下 "..audit.." 个包，请检查分流") or "核对规则结构和最后一道拦截计数")
    if not st.ok and #st.problems==0 then st.problems[1]="自检尚未通过" end
    st.overall=not st.enabled and "disabled" or (#st.problems==0 and "ok" or "bad")
    return st
end
M.rule=rule
M.label=label
M.locate=locate
M.passwall=passwall
M.isMine=isMine
return M
