-- SPDX-License-Identifier: GPL-3.0-or-later
-- The optional LuCI node picker. Nothing in daemon or install calls this file.
-- Validate a private copy with PassWall's no_run generator and xray -test.
local fs,json,uci=require "nixio.fs",require "luci.jsonc",require "uci"
local R="/tmp/chatgpt-guard/"
local db="/etc/chatgpt-guard/backup/"
local cfg="/etc/config/passwall"
local function clean()
    local h=assert(io.popen("uci -q changes passwall 2>/dev/null"))
    local v=h:read("*a"); h:close()
    return v==""
end
local function first(c,stype)
    local v
    c:foreach("passwall",stype,function(s) v=v or s end)
    return v or {}
end
local function fingerprint(d,cfgj)
    local v={}
    for _,r in ipairs((cfgj.routing or {}).rules or {}) do
        local inbound=type(r.inboundTag)=="table" and table.concat(r.inboundTag,",") or tostring(r.inboundTag or "")
        if not d.isMine(r) and inbound~="dns-in-"..d.rule and
            (r.outboundTag or ""):sub(1,#d.rule+1)~=d.rule..":" then
            v[#v+1]=table.concat({r.ruleTag or "",r.outboundTag or "",inbound,r.network or "",
                table.concat(r.domains or {},","),table.concat(r.ip or {},",")},"|")
        end
    end
    return table.concat(v,"\n")
end
local function generate(c,path)
    local g=first(c,"global")
    local mode=g.v2ray_dns_mode or "tcp"
    local v={flag="global",node=g.node,redir_port="1041",run_in_global="1",no_run="1",
        tcp_proxy_way=first(c,"global_forwarding").tcp_proxy_way or "redirect",
        loglevel=g.loglevel or "warning",dns_listen_port="15353",
        direct_dns_udp_server="127.0.0.1",direct_dns_port="53",direct_dns_query_strategy="UseIP",
        chn_list=g.chn_list or "direct",use_proxy_list="1",use_gfw_list="1"}
    if mode=="doh" then v.remote_dns_doh=g.remote_dns_doh or "https://dns.invalid/dns-query"
    elseif mode=="udp" then v.remote_dns_udp_server=g.remote_dns or "127.0.0.1"; v.remote_dns_udp_port="53"
    else v.remote_dns_tcp_server=g.remote_dns or "127.0.0.1"; v.remote_dns_tcp_port="53" end
    -- This is a separate short-lived Lua process. Only this private config is mutable.
    arg={}
    local api=require "luci.passwall.api"
    api.uci_get_c=function(section,key)
        if key then return c:get("passwall",section,key) end
        if type(section)=="string" and section:sub(1,1)=="@" then
            local typ=section:match("^@([%w_]+)%[0%]$")
            if typ then return first(c,typ) end
        end
        return c:get_all("passwall",section)
    end
    api.uci_foreach_c=function(typ,fn) return c:foreach("passwall",typ,fn) end
    -- Fresh generator state for each comparison.
    package.loaded["luci.passwall.util_xray"]=nil
    local x=require "luci.passwall.util_xray"
    local raw=x.gen_config(v)
    local obj=assert(json.parse(raw),"生成失败")
    assert(fs.writefile(path,raw))
    local rc=os.execute("XRAY_LOCATION_ASSET=/usr/share/v2ray/ V2RAY_LOCATION_ASSET=/usr/share/v2ray/ "..
        "/usr/bin/xray run -test -c "..path.." >/dev/null 2>&1")
    os.remove(path)
    assert(rc==0,"Xray 校验不通过")
    return obj
end
local function validate(c,path)
    local success,obj=pcall(generate,c,path)
    assert(success and obj and obj.routing and obj.routing.rules,"无法用当前 PassWall 生成有效的 Xray 配置，未做更改")
    return obj
end
local function restart()
    assert(os.execute("setsid sh -c 'sleep 1; /etc/init.d/passwall restart' 8>&- </dev/null >/dev/null 2>&1 &")==0,
        "未能请求重启，请在 PassWall 核对")
end
local function writeRule(c,d,id,sid)
    local pos
    c:foreach("passwall","shunt_rules",function(s) pos=pos or s[".index"] end)
    local exists=c:get("passwall",d.rule)
    if exists then
        assert(exists=="shunt_rules" and c:get("passwall",d.rule,"remarks")==d.label,
            "已有同名的其他规则，未改动")
        assert(c:delete("passwall",d.rule))
    end
    assert(c:set("passwall",d.rule,"shunt_rules"))
    local domains={"domain:chatgpt.com","domain:openai.com","domain:oaiusercontent.com",
        "domain:oaistatic.com","domain:oaistatsig.com","full:cdn.openaimerge.com"}
    assert(c:set("passwall",d.rule,"remarks",d.label))
    assert(c:set("passwall",d.rule,"network","tcp,udp"))
    assert(c:set("passwall",d.rule,"domain_list",table.concat(domains,"\n")))
    assert(c:set("passwall",sid,d.rule,id))
    if pos then assert(c:reorder("passwall",d.rule,pos)) end
    assert(c:commit("passwall"))
end

return function(d,cmd,id,action,event)
    local p=d.passwall(true)
    assert(p.can_select and p.shunt,"只支持 PassWall 的 Xray 分流节点")
    assert(clean(),"PassWall 有未提交的配置，请先处理")
    if cmd=="passwall-restart" then
        assert(p.pending and fs.access(R.."node-saved") and fs.readfile(R.."node-saved")==p.chatgpt_node,
            "没有本插件待生效的节点")
        restart()
        return {ok=true}
    end
    assert(type(id)=="string" and #id<81 and id:match("^[%w_]+$") and (not action or action=="restart"),
        "节点参数不正确")
    local selected
    for _,s in ipairs(p.nodes) do if s.id==id then selected=s.name end end
    if id=="_default" then selected="跟随默认节点" end
    assert(selected,"请选择现有节点")
    assert(fs.lstat(cfg,"type")=="reg","PassWall 配置不是常规文件")
    local original=assert(fs.readfile(cfg))
    local temp=R.."pw."..require("nixio").getpid()
    assert(fs.mkdir(temp,"700"))
    local newfile="/etc/config/.chatgpt-guard-"..require("nixio").getpid()
    local function change()
        assert(fs.mkdir(temp.."/delta","700"))
        assert(fs.writefile(temp.."/passwall",original))
        local c=uci.cursor(temp,temp.."/delta")
        assert(c:get_confdir()==temp and c:get_savedir()==temp.."/delta","独立校验目录不可用")
        local g=first(c,"global")
        assert(g.node and c:get("passwall",g.node,"protocol")=="_shunt","分流节点已改变")
        local baseline=validate(c,temp.."/trial.json")
        writeRule(c,d,id,g.node)
        local trial=validate(c,temp.."/trial.json")
        local mine,def=d.locate(trial)
        assert(mine and mine~="direct" and mine~="blackhole","没有匹配到有效代理出口")
        if id=="_default" then assert(mine==def,"未能确认默认出口")
        else assert(mine:match("^[^:]+:(.+)$")==selected,"未能确认节点指向") end
        assert(fingerprint(d,baseline)==fingerprint(d,trial),"其他分流规则也有变化，已取消")
        local contents=assert(fs.readfile(temp.."/passwall"))
        local bk=db.."passwall-"..os.date("%Y%m%d-%H%M%S").."-"..require("nixio").getpid()
        assert(not fs.lstat(bk) and fs.writefile(bk,original) and fs.chmod(bk,"600") and fs.readfile(bk)==original,"备份失败")
        assert(not fs.lstat(newfile) and fs.writefile(newfile,contents) and fs.chmod(newfile,"600"),"暂存失败")
        assert(clean() and fs.readfile(cfg)==original and fs.readfile(newfile)==contents,"校验期间配置发生变化，已取消")
        assert(os.rename(newfile,cfg),"保存失败")
    end
    local success,err=pcall(change)
    os.remove(newfile)
    for _,file in ipairs({"trial.json","delta/passwall","passwall"}) do os.remove(temp.."/"..file) end
    fs.rmdir(temp.."/delta"); fs.rmdir(temp)
    if not success then error(err) end
    fs.writefile(R.."node-saved",id)
    event("已备份 PassWall 配置并保存 ChatGPT 分流节点")
    if action=="restart" then restart() end
    return {ok=true,node=selected}
end
