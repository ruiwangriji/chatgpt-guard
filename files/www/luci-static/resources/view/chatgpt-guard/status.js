'use strict';
'require view';
'require fs';
'require ui';
'require poll';
'require dom';

/* SPDX-License-Identifier: GPL-3.0-or-later
 * Adapted from ruiwangriji/claude-guard 1.3.2, 2026-12-20.
 * ChatGPT-specific status, address details, checks and actions.
 */
/* 版式参考了 unslop（Damir Sokolovsky，@heydamir，CC BY 4.0，https://github.com/heydamir/unslop）的审查方法：
   界面本身不上色，颜色只留给线路和「被拦下」这两处。 */

var CTL = '/usr/libexec/chatgpt-guard/ctl';
var EASE = 'cubic-bezier(.22,1,.36,1)';
var MONO = 'ui-monospace,SFMono-Regular,Menlo,Consolas,"Liberation Mono",monospace';

var CSS = [
	/* 底色、分隔线和三档文字都从当前文字颜色按比例取，所以跟着路由器主题走（浅色、深色都行） */
	'.cg{max-width:1120px;font-size:14px;line-height:20px;--ok:#16a34a;--bad:#dc2626;--warn:#b45309;--line:rgba(128,128,128,.24);--raise:rgba(128,128,128,.08);--t2:inherit;--t3:inherit;--bg:#fff}',
	'@supports (color:color-mix(in srgb,red 50%,blue)){.cg{--line:color-mix(in srgb,currentColor 11%,transparent);--raise:color-mix(in srgb,currentColor 5%,transparent);--t2:color-mix(in srgb,currentColor 72%,transparent);--t3:color-mix(in srgb,currentColor 56%,transparent)}}',
	'.cg *{box-sizing:border-box}',
	'.cg-card{padding:24px;margin:0 0 16px}',
	'.cg-i{display:inline-flex;width:16px;height:16px;flex:none}.cg-i svg{width:16px;height:16px;fill:none;stroke:currentColor;stroke-width:1.5;stroke-linecap:round;stroke-linejoin:round}',
	'.cg-mono{font-family:' + MONO + ';font-variant-numeric:tabular-nums;font-size:12px}',
	'.cg-2{color:var(--t2)}.cg-3{color:var(--t3)}',
	/* 顶部：状态一句话 */
	'.cg-top{display:flex;align-items:flex-start;gap:16px}',
	'.cg-head{flex:1;min-width:0}',
	'.cg-state{display:flex;align-items:center;gap:12px;font-size:20px;line-height:28px;font-weight:500}',
	'.cg-dot{width:10px;height:10px;border-radius:50%;background:var(--t3);flex:none}',
	'.cg-ok .cg-dot{background:var(--ok)}.cg-warn .cg-dot{background:var(--warn)}.cg-bad .cg-dot{background:var(--bad)}',
	'.cg-desc{margin:4px 0 0 22px;color:var(--t2);max-width:640px}',
	'.cg-acts{display:flex;gap:8px;flex:none;position:relative}',
	'.cg-b{display:inline-flex;align-items:center;gap:4px;height:32px;padding:0 12px;margin:0;border-radius:8px;border:1px solid var(--line);background:transparent;color:inherit;font-size:13px;line-height:20px;font-weight:400;white-space:nowrap;cursor:pointer;box-shadow:none;text-transform:none;min-height:0;transition:background-color .15s ' + EASE + '}',
	'.cg-b:hover{background:var(--raise)}.cg-b:focus-visible{outline:2px solid var(--t3);outline-offset:2px}',
	'.cg-b.sm{height:28px;padding:0 8px;font-size:12px}',
	'.cg-b.pri{background:var(--ok);border-color:var(--ok);color:#fff}.cg-b.pri:hover{background:var(--ok);opacity:.92}',
	'details.cg-menu{position:relative}details.cg-menu>summary{list-style:none}details.cg-menu>summary::-webkit-details-marker{display:none}',
	'.cg-items{position:absolute;right:0;top:36px;z-index:20;min-width:176px;padding:4px;border-radius:12px;border:1px solid var(--line);background:var(--bg);box-shadow:0 8px 24px rgba(0,0,0,.08)}',
	'.cg-items button{display:block;width:100%;height:32px;padding:0 8px;margin:0;text-align:left;border:none;border-radius:8px;background:none;color:inherit;font-size:13px;font-weight:400;cursor:pointer;box-shadow:none;text-transform:none;min-height:0}',
	'.cg-items button:hover{background:var(--raise)}.cg-items button.cg-dg{color:var(--bad)}',
	/* 线路：设备 → 代理 → ChatGPT。整页只有这里和「被拦下」有颜色 */
	'.cg-route{display:grid;grid-template-columns:repeat(3,1fr);margin-top:32px}',
	'.cg-route.two{grid-template-columns:repeat(2,1fr)}',
	'.cg-st{position:relative;padding:24px 24px 0 0;min-width:0}',
	'.cg-st:before{content:"";position:absolute;left:14px;right:4px;top:4px;height:2px;background:var(--ok)}',
	'.cg-st:last-child:before{display:none}',
	'.cg-st:after{content:"";position:absolute;left:0;top:0;width:10px;height:10px;border-radius:50%;background:var(--ok)}',
	'.cg-route.idle .cg-st:before{background:repeating-linear-gradient(90deg,var(--t3) 0 4px,transparent 4px 8px)}',
	'.cg-route.idle .cg-st:after,.cg-route.cut .cg-st:after{background:var(--bg);border:2px solid var(--t3)}',
	'.cg-route.cut .cg-st:before{background:repeating-linear-gradient(90deg,var(--bad) 0 4px,transparent 4px 8px)}',
	'.cg-cut{position:absolute;top:-3px;left:50%;margin-left:-8px;color:var(--bad);background:var(--bg)}',
	'.cg-k{font-size:12px;line-height:16px;color:var(--t3)}',
	'.cg-v{font-size:16px;line-height:24px;font-weight:500;margin-top:4px;overflow-wrap:anywhere}',
	'.cg-n{font-size:13px;line-height:20px;color:var(--t2);margin-top:4px}',
	'.cg-n .cg-b{margin-top:4px}',
	'.cg-branch{display:flex;align-items:flex-start;gap:12px;margin-top:24px;padding-top:20px;border-top:1px solid var(--line)}',
	'.cg-branch>.cg-i{margin-top:2px;color:var(--bad)}.cg-branch.open>.cg-i{color:var(--warn)}',
	'.cg-grow{flex:1;min-width:0}',
	'.cg-fig{text-align:right;flex:none}',
	'.cg-num{font-family:' + MONO + ';font-variant-numeric:tabular-nums;font-size:28px;line-height:32px;font-weight:500}',
	'.cg-pend{display:flex;flex-wrap:wrap;align-items:center;gap:8px 12px;margin-top:20px;padding:12px 16px;border-radius:8px;background:var(--raise)}',
	'.cg-pend .cg-dot{background:var(--warn)}',
	/* 提醒 */
	'.cg-alerts{margin:0 0 16px;padding:16px 24px}',
	'.cg-al{display:flex;gap:12px;align-items:flex-start;padding:4px 0}.cg-al .cg-dot{background:var(--warn);margin-top:5px}',
	/* 详细内容：一张列表，细线分隔 */
	'.cg-list{padding:4px 24px;margin:0 0 16px}',
	'details.cg-row{border-top:1px solid var(--line)}details.cg-row:first-child{border-top:none}',
	'details.cg-row>summary{display:flex;align-items:center;gap:12px;min-height:48px;cursor:pointer;list-style:none}',
	'details.cg-row>summary::-webkit-details-marker{display:none}',
	'details.cg-row>summary>.cg-i{color:var(--t3);transition:transform .15s ' + EASE + '}',
	'details.cg-row[open]>summary>.cg-i{transform:rotate(90deg)}',
	'.cg-sum{margin-left:auto;color:var(--t3);text-align:right;font-size:13px}',
	'.cg-body{padding:0 0 20px 28px}',
	'.cg-body h5{margin:20px 0 8px;font-size:13px;line-height:20px;font-weight:500}',
	'.cg-body h5:first-child{margin-top:0}',
	'.cg-body p{margin:8px 0 0;font-size:13px;color:var(--t2)}',
	'.cg-s{display:inline-flex;align-items:center;gap:8px;white-space:nowrap}.cg-s i{width:8px;height:8px;border-radius:50%;background:var(--t3)}',
	'.cg-s.ok i{background:var(--ok)}.cg-s.bad i{background:var(--bad)}',
	'.cg-chips{display:flex;flex-wrap:wrap;gap:4px}',
	'.cg-chip{font-family:' + MONO + ';font-size:12px;line-height:20px;padding:0 8px;border:1px solid var(--line);border-radius:4px}',
	'.cg-chip.sh{color:var(--t3)}',
	'.cg-rec{display:flex;gap:16px;padding:8px 0;border-top:1px solid var(--line)}.cg-rec:first-child{border-top:none;padding-top:0}',
	'.cg-rec .t{flex:0 0 120px;color:var(--t3)}',
	'.cg-pre{white-space:pre-wrap;word-break:break-all;font-family:' + MONO + ';font-size:12px;line-height:16px;max-height:320px;overflow:auto;margin:0;padding:12px;border-radius:8px;background:var(--raise)}',
	'.cg-row>summary>span:nth-child(2){flex:none}.cg-chip,.cg-mono{overflow-wrap:anywhere}.cg-sum .cg-compact{display:none}',
	'@media(max-width:540px){.cg-sum .cg-compact{display:inline}.cg-sum .cg-wide{display:none}.cg-sum{min-width:0}.cg-items{right:auto;left:-48px}}',
	'.cg table.table td,.cg table.table th{padding:8px;font-size:13px}',
	'.cg-form select{width:100%;margin:8px 0 4px}.cg-form p.s{font-size:13px;opacity:.75}',
	'@media (max-width:720px){.cg-card{padding:20px 16px}.cg-list{padding:4px 16px}.cg-top{flex-wrap:wrap}.cg-head{flex:1 1 100%}.cg-acts{margin-left:22px}.cg-route,.cg-route.two{grid-template-columns:1fr}.cg-st{padding:0 0 24px 24px}.cg-st:last-child{padding-bottom:0}.cg-st:before{left:4px;right:auto;top:14px;bottom:4px;width:2px;height:auto}.cg-route.idle .cg-st:before{background:repeating-linear-gradient(180deg,var(--t3) 0 4px,transparent 4px 8px)}.cg-route.cut .cg-st:before{background:repeating-linear-gradient(180deg,var(--bad) 0 4px,transparent 4px 8px)}.cg-st:after{top:5px}.cg-cut{left:-3px;top:50%;margin:-8px 0 0}.cg-body{padding-left:0}.cg-rec{flex-direction:column;gap:0}.cg-rec .t{flex:none}}'
].join('\n');

/* 一套线条图标，同一大小、同一线宽（路径取自 lucide，ISC 许可） */
var ICONS = {
	right: '<path d="m9 18 6-6-6-6"/>',
	down: '<path d="m6 9 6 6 6-6"/>',
	ban: '<circle cx="12" cy="12" r="10"/><path d="m4.9 4.9 14.2 14.2"/>',
	x: '<path d="M18 6 6 18"/><path d="m6 6 12 12"/>'
};
function icon(name, cls) {
	var s = E('span', { 'class': 'cg-i ' + (cls || '') });
	s.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true">' + ICONS[name] + '</svg>';
	return s;
}

function ctl(args) {
	return fs.exec(CTL, args).then(function(res) {
		var out = (res.stdout || '').trim();
		if (!out) throw new Error((res.stderr || '').trim() || ('命令退出码 ' + res.code));
		var lines = out.split('\n');
		return JSON.parse(lines[lines.length - 1]);
	});
}

function pad(n) { return (n < 10 ? '0' : '') + n; }
var TZ = null;   // 路由器时区相对 UTC 的分钟数；拿不到时退回浏览器本地时间
function setTz(z) {
	var m = /^([+-])(\d\d)(\d\d)$/.exec(z || '');
	TZ = m ? (m[1] === '-' ? -1 : 1) * (parseInt(m[2], 10) * 60 + parseInt(m[3], 10)) : null;
}
function fmtTime(ts) {
	if (!ts) return '—';
	if (TZ === null) {
		var l = new Date(ts * 1000);
		return (l.getMonth() + 1) + '-' + pad(l.getDate()) + ' ' + pad(l.getHours()) + ':' + pad(l.getMinutes());
	}
	var d = new Date((ts + TZ * 60) * 1000);
	return (d.getUTCMonth() + 1) + '-' + pad(d.getUTCDate()) + ' ' + pad(d.getUTCHours()) + ':' + pad(d.getUTCMinutes());
}
function ago(ts, now) {
	if (!ts) return '从未';
	var s = Math.max(0, (now || Math.floor(Date.now() / 1000)) - ts);
	if (s < 60) return '刚刚';
	if (s < 3600) return Math.floor(s / 60) + ' 分钟前';
	if (s < 86400) return Math.floor(s / 3600) + ' 小时前';
	return Math.floor(s / 86400) + ' 天前';
}
function num(n) { return String(n || 0).replace(/\B(?=(\d{3})+(?!\d))/g, ','); }
function mark(state, text) {
	return E('span', { 'class': 'cg-s ' + (state === true ? 'ok' : state === false ? 'bad' : '') }, [E('i'), text]);
}
function mono(t) { return E('span', { 'class': 'cg-mono' }, t); }
function tbl(head, rows, empty) {
	var t = E('table', { 'class': 'table' });
	t.appendChild(E('tr', { 'class': 'tr table-titles' }, head.map(function(h) { return E('th', { 'class': 'th left' }, h); })));
	if (!rows.length)
		t.appendChild(E('tr', { 'class': 'tr' }, E('td', { 'class': 'td left', 'colspan': head.length }, E('em', {}, empty || '无'))));
	rows.forEach(function(r) {
		t.appendChild(E('tr', { 'class': 'tr' }, r.map(function(c) { return E('td', { 'class': 'td left' }, c); })));
	});
	return t;
}
function cnt(c, k) { return Number((c || {})[k] || 0); }
function station(k, v, notes, extra) {
	return E('div', { 'class': 'cg-st' }, [extra || '', E('div', { 'class': 'cg-k' }, k), E('div', { 'class': 'cg-v' }, v)].concat(
		(notes || []).filter(Boolean).map(function(n) { return E('div', { 'class': 'cg-n' }, n); })));
}

var COUNTRY = { US: '美国', JP: '日本', SG: '新加坡', HK: '香港', TW: '台湾', KR: '韩国', GB: '英国', DE: '德国', FR: '法国', NL: '荷兰',
	CA: '加拿大', AU: '澳大利亚', IN: '印度', CN: '中国大陆' };
function place(tr) {
	var c = COUNTRY[tr.loc] || tr.loc || '未知地区';
	return tr.colo ? (c + '（' + tr.colo + '）') : c;
}

return view.extend({
	open: {},

	load: function() {
		return ctl(['status']).catch(function(e) { return { overall: 'error', error: e.message }; });
	},

	act: function(args, busy, done) {
		ui.showModal('请稍候', [E('p', { 'class': 'spinning' }, busy)]);
		this.open.menu = false;
		return ctl(args).then(L.bind(function(r) {
			ui.hideModal();
			if (r && r.ok === false && r.error)
				ui.addNotification(null, E('p', {}, '没有成功：' + r.error), 'danger');
			else
				ui.addNotification(null, E('p', {}, typeof done === 'function' ? done(r) : done), 'info');
			return this.refresh();
		}, this)).catch(L.bind(function(e) {
			ui.hideModal();
			ui.addNotification(null, E('p', {}, '执行出错：' + e.message), 'danger');
			return this.refresh();
		}, this));
	},

	/* 现在是哪种情况：off 停用、bad 异常、solo 没装代理、down 代理没在运行、ok 正常 */
	mode: function(st) {
		var pw = st.passwall || {};
		if (st.overall === 'disabled') return 'off';
		if (st.overall !== 'ok') return 'bad';
		if (pw.alarm || (st.trace && st.trace.alarm)) return 'alarm';
		if (!pw.installed) return 'solo';
		if (!pw.running) return 'down';
		return 'ok';
	},

	confirmDisable: function() {
		ui.showModal('停用保护', [
			E('p', {}, this.hasProxy ?
				'停用后不再拦截。PassWall 停止、重启或宽带重拨的那段时间，ChatGPT 的连接可能直接从家里宽带出去。' :
				'停用后不再拦截。这台路由器上没有代理，停用期间设备可以直接从家里宽带访问 ChatGPT。'),
			E('p', {}, '只在排查问题时停用。停用后不会自己恢复，用完要手动启用。'),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, '取消'), ' ',
				E('button', { 'class': 'btn cbi-button-negative', 'click': L.bind(function() {
					return this.act(['disable'], '正在停用', '保护已停用');
				}, this) }, '停用')
			])
		]);
	},

	confirmRestart: function() {
		ui.showModal('重启 PassWall', [
			E('p', {}, 'PassWall 重启时，所有依赖它的连接会短暂中断。防直连规则继续拦截已知地址。'),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, '取消'), ' ',
				E('button', { 'class': 'btn cbi-button-negative', 'click': L.bind(function() {
					return this.act(['passwall-restart'], '正在重启 PassWall', 'PassWall 正在重启，约半分钟后恢复');
				}, this) }, '现在重启')
			])
		]);
	},

	/* 给 ChatGPT 换出口节点 */
	changeNode: function(st) {
		var pw = st.passwall || {}, self = this;
		var sel = E('select', { 'class': 'cbi-input-select' }, [
			E('option', { 'value': '_default' }, '跟随默认节点（' + (pw.default_node_name || '—') + '）')
		].concat((pw.nodes || []).map(function(n) { return E('option', { 'value': n.id }, n.name); })));
		sel.value = pw.pinned ? pw.chatgpt_node : '_default';
		if (sel.selectedIndex < 0) sel.selectedIndex = 0;
		var go = function(restart) {
			var id = sel.value;
			var name = sel.options[sel.selectedIndex].textContent;
			return self.act(restart ? ['passwall-apply', id, 'restart'] : ['passwall-apply', id],
				restart ? '正在校验、保存并重启 PassWall' : '正在校验并保存',
				function(r) {
					return restart ? ('已改成「' + (r.node || name) + '」，PassWall 正在重启，约半分钟后生效') :
						('已改成「' + (r.node || name) + '」，PassWall 下次重启后生效');
				});
		};
		ui.showModal('ChatGPT 走哪个节点', [
			E('div', { 'class': 'cg-form' }, [
				sel,
				E('p', { 'class': 's' }, '在 PassWall 添加或更新 ChatGPT 专用域名规则，包含 API 和 Codex。保存前先校验配置并备份，不更改默认节点。'),
				E('p', { 'class': 's' }, '「保存」等 PassWall 下次重启生效。「保存并重启」会立即中断所有经过 PassWall 的连接。')
			]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, '取消'), ' ',
				E('button', { 'class': 'btn cbi-button-negative', 'click': function() { return go(true); } }, '保存并重启'), ' ',
				E('button', { 'class': 'btn cbi-button-action important', 'click': function() { return go(false); } }, '保存')
			])
		]);
	},

	top: function(st, m) {
		var self = this, cls, title, desc;
		if (m === 'ok') {
			cls = 'cg-ok'; title = '保护正常';
			desc = (st.passwall || {}).backend === 'hysteria2' ?
				'PassWall 的 Hysteria 2 客户端正在运行。已知地址的直连仍会被拦下；此状态不代表已验证出口。' :
				'ChatGPT 走代理。代理断开时，会拦下已知地址的直连，代理恢复后自动恢复。';
		} else if (m === 'alarm') {
			cls = 'cg-warn'; title = '请检查出口';
			desc = st.passwall.alarm || st.trace.alarm;
		} else if (m === 'solo') {
			cls = 'cg-ok'; title = '保护正常';
			desc = '这台路由器没有装代理，发往 ChatGPT 已知地址的直连会被拦下。设备自己开了代理的不受影响。';
		} else if (m === 'down') {
			cls = 'cg-warn'; title = '代理没在运行';
			desc = '已知地址的直连仍会被拦下。PassWall 恢复后自动恢复。';
		} else if (m === 'off') {
			cls = 'cg-off'; title = '保护已停用';
			desc = this.hasProxy ? '现在没有拦截。代理不可用时，ChatGPT 的连接会直接从家里宽带出去。' : '现在没有拦截，设备可以直接从家里宽带访问 ChatGPT。';
		} else {
			cls = 'cg-bad'; title = '保护异常';
			desc = (st.problems || []).join('、') + '。请展开「保护检查」查看详情。';
		}
		var acts = [];
		if (m === 'off') {
			acts.push(E('button', { 'class': 'cg-b pri', 'click': function() { return self.act(['enable'], '正在启用', '保护已启用'); } }, '启用保护'));
		} else {
			if (m === 'bad')
				acts.push(E('button', { 'class': 'cg-b pri', 'click': function() { return self.act(['repair'], '正在重新加载规则', '已重新加载规则'); } }, '立即修复'));
			else
				acts.push(E('button', { 'class': 'cg-b', 'click': function() { return self.act(['selftest'], '正在自检', function(r) {
					return r.ok ? '自检完成' : '有检查未通过，请展开「保护检查」';
				}).then(function() { return self.detect(true); }); } }, '自检'));
			var menu = E('details', { 'class': 'cg-menu' }, [
				E('summary', { 'class': 'cg-b' }, ['更多', icon('down')]),
				E('div', { 'class': 'cg-items' }, [
					E('button', { 'click': function() {
						return self.act(['refresh'], '正在更新地址列表', function(r) {
							return '已解析 ' + (r.count || 0) + ' 个域名，未解析的保留原有地址';
						});
					} }, '更新地址列表'),
					E('button', { 'click': function() { return self.act(['repair'], '正在重新加载规则', '已重新加载规则'); } }, '重新加载规则'),
					E('button', { 'click': function() { return self.act(['reset'], '正在清零', '拦截计数已清零'); } }, '拦截计数清零'),
					E('button', { 'class': 'cg-dg', 'click': function() { self.open.menu = false; self.confirmDisable(); } }, '停用保护')
				])
			]);
			if (this.open.menu) menu.setAttribute('open', '');
			menu.addEventListener('toggle', function() { self.open.menu = menu.open; });
			acts.push(menu);
		}
		return [cls, E('div', { 'class': 'cg-top' }, [
			E('div', { 'class': 'cg-head' }, [
				E('div', { 'class': 'cg-state' }, [E('span', { 'class': 'cg-dot' }), title]),
				E('div', { 'class': 'cg-desc' }, desc)
			]),
			E('div', { 'class': 'cg-acts' }, acts)
		])];
	},

	/* 线路：设备 → 代理 → ChatGPT；下面是被拦下的直连 */
	route: function(st, m) {
		var self = this, pw = st.passwall || {}, tr = st.trace || {}, c = st.counts || {};
		var lan = cnt(c, 'fwd4') + cnt(c, 'fwd6'), own = cnt(c, 'out4') + cnt(c, 'out6'), audit = cnt(c, 'audit4') + cnt(c, 'audit6');
		var total = lan + own + audit;

		var since = '自 ' + (st.counters_since ? fmtTime(st.counters_since) : '插件加载') + ' 起';
		var out = [];
		var dev = station('从', '家里的设备');

		if (!pw.installed) {
			var blocked = (m !== 'off' && st.rules);
			out.push(E('div', { 'class': 'cg-route two ' + (blocked ? 'cut' : 'idle') }, [
				station('从', '家里的设备', [blocked ? '直连家里宽带：拦下' : '直连家里宽带：没有拦'],
					blocked ? icon('x', 'cg-cut') : ''),
				station('到', 'ChatGPT', [blocked ? '已知地址受保护' : '可以直接连上'])
			]));
			out.push(E('div', { 'class': 'cg-branch' + (blocked ? '' : ' open') }, [
				icon('ban'),
				E('div', { 'class': 'cg-grow' }, [
					E('div', {}, blocked ? '已拦下的直连' : '直连现在没有拦'),
					E('div', { 'class': 'cg-n' }, blocked ?
						(since) :
						'启用保护后才会拦')
				]),
				blocked ? E('div', { 'class': 'cg-fig' }, [E('div', { 'class': 'cg-num' }, num(total)), E('div', { 'class': 'cg-k' }, '次')]) : ''
			]));
			out.push(E('div', { 'class': 'cg-n', 'style': 'margin-top:16px' },
				'设备上自己开了代理的，连接发往代理服务器，不走这条线。装上 PassWall 后，线路上会多出代理这一站，可以给 ChatGPT 选节点。'));
			return out;
		}

		var live = pw.running && m === 'ok' && !pw.alarm;
		var how = pw.route_note || (pw.shunt ? '跟随默认节点' : '跟随全局节点');
		var pn = [];
		if (pw.running) pn.push(how);
		if (pw.shunt && pw.can_select && pw.running && st.ok) pn.push(E('button', { 'class': 'cg-b sm', 'click': function() { self.changeNode(st); } }, '换节点'));
		var cn = [];
		if (!pw.running) cn.push('代理恢复后自动恢复');
		else if (self.tracing) cn.push('正在检测出口…');
		else if (!tr.time || tr.skip) cn.push(tr.error || '出口还没检测');
		else if (tr.ok) {
			cn.push(tr.alarm ? E('span', { 'style': 'color:var(--bad)' }, tr.alarm) : ('出口在' + place(tr)));
			cn.push([mono(tr.ip), E('span', { 'class': 'cg-3' }, ' · ' + ago(tr.time, st.time) + '检测')]);
		} else {
			cn.push(tr.error || '出口检测没连上');
			cn.push(E('span', { 'class': 'cg-3' }, ago(tr.time, st.time) + '检测'));
		}

		out.push(E('div', { 'class': 'cg-route ' + (live ? '' : 'idle') }, [
			dev,
			station('经过 PassWall', pw.running ? (pw.effective_name || '—') : '没在运行', pn),
			station('到', pw.running ? 'ChatGPT' : 'ChatGPT 暂停连接', cn)
		]));
		if (pw.pending)
			out.push(E('div', { 'class': 'cg-pend' }, [
				E('span', { 'class': 'cg-dot' }),
				E('div', { 'class': 'cg-grow' }, '还没生效：' + (pw.pending_note || 'PassWall 下次重启后生效')),
				pw.may_restart ? E('button', { 'class': 'cg-b sm', 'click': function() { self.confirmRestart(); } }, '重启 PassWall') : ''
			]));

		var open = (m === 'off' || !st.rules);
		var info = [];

		if (own && lan) info.push('其中路由器自己 ' + num(own) + ' 次');
		info.push(since);
		out.push(E('div', { 'class': 'cg-branch' + (open ? ' open' : '') }, [
			icon('ban'),
			E('div', { 'class': 'cg-grow' }, [
				E('div', {}, open ? (m === 'off' ? '直连保护已停用' : '无法确认直连保护') : '不经代理、直连家里宽带：拦下'),
				E('div', { 'class': 'cg-n' }, open ? (m === 'off' ? '启用保护后才会拦' : '请检查规则') : info.join(' · '))
			]),
			open ? '' : E('div', { 'class': 'cg-fig' }, [E('div', { 'class': 'cg-num' }, num(total)), E('div', { 'class': 'cg-k' }, '次已拦下')])
		]));
		if (audit)
			out.push(E('div', { 'class': 'cg-n', 'style': 'margin-top:12px;color:var(--bad)' }, '最后一道检查拦下了 ' + num(audit) + ' 个包，请检查前两道规则和分流配置'));
		return out;
	},

	alerts: function(st) {
		var list = [], pw = st.passwall || {};
		if (pw.alarm && st.overall !== 'ok') list.push(pw.alarm);
		if (st.ignored) list.push('有 ' + st.ignored + ' 个额外地址无效，已跳过');
		var missing = (st.dns || {}).missing || [];
		if (missing.length) list.push('核心域名解析不完整，已保留旧地址。' + missing.join('、'));
		if (!list.length) return '';
		return E('div', { 'class': 'cbi-section cg-alerts' }, list.map(function(t) {
			return E('div', { 'class': 'cg-al' }, [E('span', { 'class': 'cg-dot' }), E('div', {}, t)]);
		}));
	},

	row: function(id, title, sum, body, forceOpen) {
		var self = this;
		var isOpen = (id in this.open) ? this.open[id] : !!forceOpen;
		var d = E('details', { 'class': 'cg-row', 'id': 'cg-sec-' + id }, [
			E('summary', {}, [icon('right'), E('span', {}, title), E('span', { 'class': 'cg-sum' }, sum || '')]),
			E('div', { 'class': 'cg-body' }, body)
		]);
		if (isOpen) d.setAttribute('open', '');
		d.addEventListener('toggle', function() { self.open[id] = d.open; });
		return d;
	},

	rowBlocks: function(st) {
		var all = st.blocks || [], b = all.slice(0, 10);
		var body = [b.length ? E('div', {}, b.map(function(x) {
			var kinds = [];
			if (x.lan) kinds.push('家里的设备 ' + num(x.lan) + ' 个包');
			if (x.own) kinds.push('路由器自己 ' + num(x.own) + ' 个包');
			if (x.audit) kinds.push('出网复核 ' + num(x.audit) + ' 个包');
			return E('div', { 'class': 'cg-rec' }, [
				E('span', { 'class': 't cg-mono' }, fmtTime(x.time)),
				E('span', {}, (x.earlier ? '此前累计拦下' : '拦下') + ' · ' + kinds.join('、'))
			]);
		})) : E('p', { 'style': 'margin:0' }, '没有拦截记录')];
		body.push(E('p', {}, '按检查时段合并，在内存里保留最近 30 条，显示最新 10 条。只统计拦下的数据包，不记录设备、会话和正文。自检不计入。'));
		return this.row('blocks', '拦截记录', all.length ? all.length + ' 条' : '无', body, false);
	},

	rowChecks: function(st) {
		var checks = st.checks || [];
		var bad = checks.filter(function(c) { return c.ok === false; }).length;
		var pass = checks.filter(function(c) { return c.ok === true; }).length;
		var sum = st.overall === 'disabled' ? '已停用' : (bad ? bad + ' 项不通过' : pass + '/' + checks.length + ' 通过');
		var body = st.overall === 'disabled' ? [E('p', { 'style': 'margin:0' }, '保护已停用，不做检查')] : [
			tbl(['检查项', '结果', '说明'], checks.map(function(c) {
				return [c.name, mark(c.ok, c.ok === true ? '通过' : c.ok === false ? '不通过' : '跳过'),
					(c.detail || '') + (c.time ? '，' + ago(c.time, st.time) : '')];
			})),
			E('p', {}, '每 10 秒核对规则，每分钟用保留的测试地址检查拦截。没有默认路由的协议会跳过。自检不代表所有服务地址都已收录。')
		];
		return this.row('checks', '保护检查', sum, body, bad > 0);
	},

	rowTargets: function(st) {
		var dns = st.dns || {}, hosts = st.hosts || [], n = st.web4 + st.web6;
		var upd = dns.time ? ago(dns.time, st.time) + '更新' : '使用内置地址';
		var body = [
			E('h5', {}, '网页、登录、API 和 Codex'),
			E('p', {}, '对已知地址拦截 TCP 和 UDP 的 80、443 端口。IPv4 有 ' + st.web4 + ' 个，IPv6 有 ' + st.web6 + ' 个。'),
			E('p', {}, (dns.time ? '本次解析了 ' + (dns.count || 0) + '/' + hosts.length + ' 个域名。' : '') +
				'代理运行时每 ' + st.refresh + ' 分钟刷新。解析失败时保留旧地址。'),
			tbl(['域名', '已保护的地址', '本次解析'], hosts.map(function(h) {
				return [mono(h.name), E('div', { 'class': 'cg-chips' }, (h.ips || []).length ? h.ips.map(function(ip) {
					return E('span', { 'class': 'cg-chip' }, ip);
				}) : ['暂无地址']), (h.current || []).length ? mark(true, h.current.length + ' 个') : mark(null, dns.time ? '未取到' : '未刷新')];
			})),
			E('h5', {}, 'DNS 应答学习'),
			E('p', {}, !st.dnsIntegration ? '没有启用。' : st.dnsPending ? '配置已写入，等 DNS 服务下次正常启动加载。内置地址和定期解析已独立生效。' :
				'当前集合里有 IPv4 地址 ' + st.learned4 + ' 个、IPv6 地址 ' + st.learned6 + ' 个。'),
			E('h5', {}, '语音通话'),
			E('p', {}, st.voice ? ('已保护 ' + num(st.voice) + ' 个语音地址，拦截 UDP 3478 和 TCP 443。地址来自随版本更新的 OpenAI 语音清单。') : '语音保护已关闭。'),
			E('p', {}, '只拦截已知地址。加密 DNS、未收录的新地址或其他网关可能绕开保护，共用同一地址的其他网站也可能被拦。')
		];
		if ((st.extra || []).length) {
			body.push(E('h5', {}, '手动添加'));
			body.push(E('div', { 'class': 'cg-chips' }, st.extra.map(function(ip) { return E('span', { 'class': 'cg-chip' }, ip); })));
		}
		var web = n + ' 个网页地址', voice = st.voice ? ' + ' + num(st.voice) + ' 个语音地址' : '';
		return this.row('targets', '拦的地址', [
			E('span', { 'class': 'cg-wide' }, web + voice + ' · ' + upd),
			E('span', { 'class': 'cg-compact' }, '网页 ' + n + (st.voice ? ' · 语音 ' + num(st.voice) : ''))
		], body, false);
	},

	rowLogs: function(st) {
		var lines = (st.events || '').trim().split('\n').reverse();
		return this.row('logs', '日志', '版本 ' + (st.version || ''), [
			E('h5', {}, '插件事件，新的在上'),
			E('pre', { 'class': 'cg-pre' }, lines.join('\n') || '无'),
			E('h5', {}, '出口检测'),
			E('p', {}, '检测仅通过本机 PassWall 的 SOCKS 入口，向 chatgpt.com 发起匿名 HTTPS 请求。地区和机房由网站边缘节点返回。结果只代表这次检测，其他客户端的分流可能不同。'),
			E('p', {}, st.trace && st.trace.time ? fmtTime(st.trace.time) + ' · ' + (st.trace.ok ? '检测成功' : st.trace.error || '没有结果') : '还没有检测')
		], false);
	},

	detect: function(force) {
		var self = this, st = self.last || {}, pw = st.passwall || {};
		if (self.tracing || !st.ok || !pw.running || !pw.local_socks || (!force && !st.trace_due)) return;
		self.tracing = true;
		self.update(st);
		return ctl([force ? 'trace' : 'trace-auto']).catch(function(e) {
			if (force) ui.addNotification(null, E('p', {}, e.message), 'danger');
		}).then(function() {
			self.tracing = false;
			return self.refresh();
		});
	},

	refresh: function() {
		return ctl(['status']).then(L.bind(this.update, this)).catch(L.bind(function(e) {
			this.update({ overall: 'error', error: e.message });
		}, this));
	},

	/* 卡片的底色跟主题走：读出来给站点圆点和弹出菜单用 */
	syncBg: function() {
		var el = this.root && this.root.querySelector('.cbi-section');
		while (el && el !== document.documentElement) {
			var b = window.getComputedStyle(el).backgroundColor;
			if (b && b !== 'transparent' && !/rgba\(\s*\d+,\s*\d+,\s*\d+,\s*0\s*\)/.test(b)) {
				this.page.style.setProperty('--bg', b);
				return;
			}
			el = el.parentElement;
		}
	},

	update: function(st) {
		if (!this.root) return;
		if (st.overall === 'error' || st.error) {
			this.last = null;
			dom.content(this.root, E('div', { 'class': 'cbi-section cg-card cg-bad' }, E('div', { 'class': 'cg-top' }, E('div', { 'class': 'cg-head' }, [
				E('div', { 'class': 'cg-state' }, [E('span', { 'class': 'cg-dot' }), '读不到状态']),
				E('div', { 'class': 'cg-desc' }, (st.error || '') + '。可以在路由器上执行 /usr/libexec/chatgpt-guard/ctl status 看原因。')
			]))));
			return;
		}
		this.last = st;
		setTz(st.tz);
		this.hasProxy = !!(st.passwall && st.passwall.installed);
		var m = this.mode(st);
		var top = this.top(st, m);
		dom.content(this.root, [
			E('div', { 'class': 'cbi-section cg-card ' + top[0] }, [top[1]].concat(this.route(st, m))),
			this.alerts(st),
			E('div', { 'class': 'cbi-section cg-list' }, [
				this.rowBlocks(st),
				this.rowChecks(st),
				this.rowTargets(st),
				this.rowLogs(st)
			])
		]);
		this.syncBg();
	},

	render: function(st) {
		this.root = E('div', {});
		this.page = E('div', { 'class': 'cg' }, [E('style', {}, CSS), E('h2', {}, 'ChatGPT 防直连'), this.root]);
		this.update(st);
		window.setTimeout(L.bind(this.syncBg, this), 0);
		var self = this;
		window.setTimeout(function() { self.detect(false); }, 0);
		poll.add(function() { return self.refresh().then(function() { return self.detect(false); }); }, 10);
		return this.page;
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
