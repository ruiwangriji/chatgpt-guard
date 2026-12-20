'use strict';
'require view';
'require form';
'require uci';
'require fs';

/* SPDX-License-Identifier: GPL-3.0-or-later
 * Adapted from ruiwangriji/claude-guard 1.3.2, 2026-12-20.
 */
var CTL = '/usr/libexec/chatgpt-guard/ctl';

function ctl(args) {
	return fs.exec(CTL, args).then(function(res) {
		var out = (res.stdout || '').trim();
		if (!out) throw new Error((res.stderr || '').trim() || ('命令退出码 ' + res.code));
		var lines = out.split('\n');
		return JSON.parse(lines[lines.length - 1]);
	});
}

var CSS = '.cg-box{padding:10px 14px;border-radius:10px;background:rgba(128,128,128,.1);line-height:1.8}';

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('chatgpt_guard'),
			ctl(['status']).catch(function() { return {}; })
		]);
	},

	render: function(data) {
		var st = (data && data[1]) || {};
		var pw = st.passwall || {};
		var statusUrl = L.url('admin/services/chatgpt_guard/status');
		var m, s, o;

		m = new form.Map('chatgpt_guard', 'ChatGPT 防直连 · 设置',
			'平时不用改这里。给 ChatGPT 换出口节点、运行自检、更新地址列表都在「状态」页。');
		s = m.section(form.NamedSection, 'main', 'guard');
		s.anonymous = true;
		s.addremove = false;
		s.tab('common', '常用');
		s.tab('advanced', '高级');

		// ---------------- 常用
		o = s.taboption('common', form.DummyValue, '_exit', 'ChatGPT 出口');
		o.rawhtml = true;
		o.cfgvalue = function() {
			if (!pw.installed)
				return '<div class="cg-box">这台路由器没有安装 PassWall，现在只做拦截。装上 PassWall 后可以给 ChatGPT 选出口节点。</div>';
			if (!pw.shunt)
				return '<div class="cg-box">PassWall 用的是单个节点，ChatGPT 跟着它走，没法单独指定。要单独指定，先在 PassWall 里把节点换成分流节点。</div>';
			if (!pw.can_select) return '<div class="cg-box">当前分流配置不支持在本页切换，请使用 PassWall 管理节点。</div>';
			return '<div class="cg-box">在 <a href="' + statusUrl + '">状态页</a> 的 PassWall 节点下点「换节点」。只在你保存时写入专用分流规则。</div>';
		};

		o = s.taboption('common', form.Flag, 'voice', '语音直连保护',
			'按 OpenAI 语音地址清单，拦截 UDP 3478 和回退使用的 TCP 443。');
		o.default = '1';
		o.rmempty = false;

		o = s.taboption('common', form.Flag, 'trace', '自动检测出口',
			'只在打开状态页时检测，间隔至少 10 分钟。通过本机 PassWall 的 SOCKS 入口匿名访问 chatgpt.com，不带登录信息。关闭后可点「自检」手动检测。');
		o.default = '1';
		o.rmempty = false;

		o = s.taboption('common', form.DummyValue, '_learning', 'DNS 应答学习');
		o.cfgvalue = function() {
			return !st.dnsIntegration ? '没有启用。安装时加 --dnsmasq 可开启。' : st.dnsPending ?
				'配置已写入，等 DNS 服务下次正常启动加载。内置地址和定期刷新已独立生效。' :
				'已配置。当前已学习 ' + ((st.learned4 || 0) + (st.learned6 || 0)) + ' 个地址。';
		};

		// ---------------- 高级
		o = s.taboption('advanced', form.Value, 'refresh_minutes', '域名刷新间隔（分钟）',
			'检测到 PassWall 规则及代理进程后，通过路由器当前 DNS 解析目标。默认每 30 分钟一次。');
		o.datatype = 'range(5,1440)';
		o.rmempty = false;
		o = s.taboption('advanced', form.Value, 'retain_hours', '旧地址保留时间（小时）',
			'域名换地址后，客户端可能仍持有旧缓存。解析失败会保留上次的结果。内置地址随版本更新，DNS 应答学习集合单独保留 72 小时。');
		o.datatype = 'range(6,336)';
		o.rmempty = false;

		o = s.taboption('advanced', form.DynamicList, 'extra', '额外保护的单个 IP',
			'在 TCP / UDP 80、443 端口阻止直连。不要填写域名、网段、局域网或代理节点的地址。共享同一 IP 的其他站点也会受影响。');
		o.datatype = 'ipaddr("nomask")';
		o.validate = function(section, value) {
			if (!value) return true;
			if (value.indexOf(':') !== -1)
				return /^[23][0-9a-f]{3}:[0-9a-f:]+$/i.test(value) || '仅接受全球单播 IPv6 地址';
			var x = value.split('.').map(Number), a = x[0], b = x[1];
			return (x.length === 4 && x.join('.') === value && a > 0 && a < 224 && a !== 10 && a !== 127 &&
				!(a === 100 && b >= 64 && b < 128) && !(a === 169 && b === 254) &&
				!(a === 172 && b >= 16 && b < 32) && !(a === 192 && b === 168) &&
				!(a === 198 && (b === 18 || b === 19))) || '请填写单个公网 IP 地址';
		};
		return m.render().then(function(node) {
			node.insertBefore(E('style', {}, CSS), node.firstChild);
			return node;
		});
	}
});
