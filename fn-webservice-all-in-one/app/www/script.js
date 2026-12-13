layui.use(['element', 'table', 'layer', 'form'], function () {
    var element = layui.element;
    var table = layui.table;
    var layer = layui.layer;
    var form = layui.form;
    var $ = layui.$;

    var apiBase = "/cgi/ThirdParty/webstack/index.cgi";

    // --- Common Helpers ---
    function reloadSites() {
        table.reload('site-table');
    }

    function apiPost(url, body, successMsg, callback) {
        var loading = layer.load(2);
        fetch(apiBase + url, {
            method: "POST",
            body: body,
            headers: { "Content-Type": "text/plain" }
        })
            .then(res => res.json())
            .then(data => {
                layer.close(loading);
                if (data.ok || data.message) {
                    if (successMsg) layer.msg(successMsg, { icon: 1 });
                    if (callback) callback(data);
                } else {
                    layer.alert("操作失败: " + (data.error || "未知错误"), { icon: 2 });
                }
            })
            .catch(err => {
                layer.close(loading);
                layer.alert("请求失败: " + err.message, { icon: 2 });
            });
    }

    function apiJSON(url, method, data, successMsg, callback) {
        var loading = layer.load(2);
        var options = {
            method: method,
            headers: { "Content-Type": "application/json" }
        };
        if (data) options.body = JSON.stringify(data);

        fetch(apiBase + url, options)
            .then(res => res.json())
            .then(resData => {
                layer.close(loading);
                if (!resData.error) {
                    if (successMsg) layer.msg(successMsg, { icon: 1 });
                    if (callback) callback(resData);
                } else {
                    layer.alert("操作失败: " + (resData.error || "未知错误"), { icon: 2 });
                }
            })
            .catch(err => {
                layer.close(loading);
                layer.alert("请求失败: " + err.message, { icon: 2 });
            });
    }

    // --- Install Log Helper ---
    function showInstallLog(type, api, body, successMsg, callback) {
        var logContent = "";
        var logLayer = layer.open({
            type: 1,
            title: '安装进度日志',
            area: ['800px', '600px'],
            content: '<div style="padding:10px;background:#333;color:#eee;height:100%;box-sizing:border-box;overflow:auto;"><pre id="install-log-content" style="white-space:pre-wrap;word-break:break-all;font-family:monospace;"></pre></div>',
            btn: ['关闭'],
            yes: function (index) {
                layer.close(index);
            }
        });

        var logInterval = setInterval(function () {
            fetch(apiBase + "/api/install/log", {
                method: "POST",
                body: "type=" + type
            }).then(r => r.json()).then(d => {
                if (d.ok && d.log) {
                    $('#install-log-content').text(d.log);
                    var div = $('#install-log-content').parent()[0];
                    div.scrollTop = div.scrollHeight;
                }
            });
        }, 1000);

        // Start actual install
        fetch(apiBase + api, {
            method: "POST",
            body: body,
            headers: { "Content-Type": "text/plain" }
        }).then(r => r.json()).then(data => {
            clearInterval(logInterval);
            // Fetch log one last time
            fetch(apiBase + "/api/install/log", { method: "POST", body: "type=" + type })
                .then(r => r.json()).then(d => {
                    if (d.ok && d.log) {
                        $('#install-log-content').text(d.log);
                        if (data.ok) {
                            $('#install-log-content').append('\n\n[SUCCESS] ' + successMsg);
                        } else {
                            $('#install-log-content').append('\n\n[ERROR] ' + (data.error || "安装失败"));
                        }
                        var div = $('#install-log-content').parent()[0];
                        div.scrollTop = div.scrollHeight;
                    }
                });

            if (data.ok) {
                layer.msg(successMsg, { icon: 1 });
                if (callback) callback(data);
            } else {
                layer.alert("安装失败: " + (data.error || "未知错误") + "<br>请查看日志", { icon: 2 });
            }
        }).catch(err => {
            clearInterval(logInterval);
            layer.alert("请求失败: " + err.message, { icon: 2 });
        });
    }

    // --- Navigation Logic ---
    $('.layui-nav-item a').click(function () {
        var id = $(this).data('id');
        if (id) switchTab(id);
    });

    function switchTab(id) {
        // Hide all views
        $('#view-system, #view-sites, #view-certs, #view-logs, #view-php, #view-settings').hide();
        // Show target with vertical flex layout to prevent elements from sitting side-by-side
        $('#view-' + id).css('display', 'flex').css('flex-direction', 'column').show();

        // Load content if needed
        if (id === 'system') {
            loadStatus();
        } else if (id === 'sites') {
            table.resize('site-table');
        } else if (id === 'certs') {
            reloadCerts();
            table.resize('cert-table');
        } else if (id === 'logs') {
            loadLogs();
        } else if (id === 'php') {
            loadPhpPage();
        } else if (id === 'settings') {
            loadUploadLimit();
        }
    }

    // --- System Environment ---
    function loadStatus() {
        // 站点数量 + 资源占用
        fetch(apiBase + "/api/resource-usage").then(r => r.json()).then(data => {
            if (data.ok) {
                $('#site-count-hero').text(data.sites);
                var cm = (data.comp_mem || "0,0,0,0").split(',');
                var memPct = data.mem_total > 0 ? Math.round(data.mem_used * 100 / data.mem_total) : 0;
                var compSum = (parseInt(cm[0]) || 0) + (parseInt(cm[1]) || 0) + (parseInt(cm[2]) || 0) + (parseInt(cm[3]) || 0);
                $('#resource-usage').html(
                    '<span style="margin-right:18px;"><b>组件合计</b> <span style="font-size:17px;color:#1E6FFF;font-weight:800;">' + compSum + ' MB</span></span>' +
                    '<span><b>系统内存</b> ' + data.mem_used + ' / ' + data.mem_total + ' MB (' + memPct + '%)</span>' +
                    '<span><b>负载</b> ' + (data.load || '') + '</span>' +
                    '<span><b>数据占用</b> ' + (data.disk || '') + '</span>' +
                    '<span><b>Nginx</b> ' + (cm[0] || 0) + ' MB</span>' +
                    '<span><b>Apache</b> ' + (cm[1] || 0) + ' MB</span>' +
                    '<span><b>MariaDB</b> ' + (cm[2] || 0) + ' MB</span>' +
                    '<span><b>PHP-FPM</b> ' + (cm[3] || 0) + ' MB</span>'
                );
            }
        }).catch(function () {});
        
        // Web Server Driver
        fetch(apiBase + "/api/web-server/settings").then(r => r.json()).then(data => {
            if (data.ok) {
                window.currentWsType = data.type;
                form.val('form-driver-settings', { "ws_type": data.type });

                // Card order: highlight no longer needed, they are independent
                if (data.type === 'apache') {
                    $('#view-system-cards').css('flex-direction', 'row-reverse');
                } else {
                    $('#view-system-cards').css('flex-direction', 'row');
                }
            }
        });

        // Nginx
        fetch(apiBase + "/api/nginx/status").then(r => r.json()).then(data => {
            var el = $('#nginx-status');
            if (data.installed) {
                var statusColor = data.running ? '#5FB878' : '#FF5722';
                var statusText = data.running ? '运行中' : '未运行';
                var html = `<div style="color:${statusColor}"><i class="layui-icon ${data.running ? 'layui-icon-ok-circle' : 'layui-icon-close-fill'}"></i> ${statusText} (${data.version || ''})</div>`;
                html += data.config_exists ? '<div>配置文件: <span style="color:#5FB878">正常</span></div>' : '<div>配置文件: <span style="color:#FF5722">缺失</span></div>';
                el.html(html);
            } else {
                el.html('<span style="color:#FF5722">未检测到系统 Nginx</span><div style="font-size:12px;color:#999;margin-top:5px">请确保环境中已安装并启动 Nginx 服务</div>');
            }
        }).catch(() => $('#nginx-status').text('获取失败'));
        
        // Apache
        fetch(apiBase + "/api/apache/status").then(r => r.json()).then(data => {
            var el = $('#apache-status');
            if (data.installed) {
                var statusColor = data.running ? '#5FB878' : '#FF5722';
                var statusText = data.running ? '运行中' : '未运行';
                var html = `<div style="color:${statusColor}"><i class="layui-icon ${data.running ? 'layui-icon-ok-circle' : 'layui-icon-close-fill'}"></i> ${statusText} (${data.version || ''})</div>`;
                html += data.config_exists ? '<div>配置文件: <span style="color:#5FB878">正常</span></div>' : '<div>配置文件: <span style="color:#FF5722">缺失</span></div>';
                
                // Smart module detection UI
                if (data.modules) {
                    html += '<div style="margin-top:8px; display:flex; gap:4px; flex-wrap:wrap;">';
                    Object.keys(data.modules).forEach(m => {
                        var active = data.modules[m];
                        var color = active ? 'layui-bg-green' : 'layui-bg-orange';
                        var cursor = active ? 'default' : 'pointer';
                        var title = active ? '组件已就绪' : '组件缺失，点击查看修复命令';
                        html += `<span class="layui-badge ${color} mod-badge" data-mod="${m}" data-active="${active}" style="font-size:10px; cursor:${cursor};" title="${title}">${m}</span>`;
                    });
                    html += '</div>';
                }
                
                if (data.default_site_enabled) {
                    html += '<div style="margin-top:5px; color:#FFB800; font-size:11px;"><i class="layui-icon layui-icon-tips"></i> 检测到 000-default 启用，可能冲突</div>';
                }

                el.html(html);
                
                // Bind click events for badges
                el.find('.mod-badge').click(function() {
                    var m = $(this).data('mod');
                    var active = $(this).data('active');
                    if (!active) {
                        var cmd = `sudo a2enmod ${m} && sudo systemctl restart apache2`;
                        layer.alert(`检测到 Apache 核心组件 <b>${m}</b> 未启用。<br><br><b>修复建议：</b><br><code style="background:#f2f2f2;padding:4px;display:block;margin-top:5px;">${cmd}</code>`, {title: '环境体检建议', icon: 7});
                    }
                });
            } else {
                el.html('<span style="color:#999">未检测到系统 Apache</span>');
            }
        }).catch(() => $('#apache-status').text('获取失败'));

        // PHP
        fetch(apiBase + "/api/php/status").then(r => r.json()).then(data => {
            var el = $('#php-status');
            if (data.installed && data.versions && data.versions.length > 0) {
                var html = '';
                data.versions.forEach(v => {
                    var statusColor = v.running ? '#5FB878' : '#FF5722';
                    var statusText = v.running ? '运行中' : '未运行';
                    html += `<div style="margin-bottom:8px; padding-bottom:8px; border-bottom:1px solid #f6f6f6 last-child:border-0">
                                <span style="font-weight:bold; color:var(--primary-blue)">PHP ${v.version}</span> 
                                <span style="margin-left:10px; color:${statusColor}"><i class="layui-icon layui-icon-circle-dot"></i> ${statusText}</span>
                             </div>`;
                });
                el.html(html);
            } else {
                el.html('<span style="color:#FF5722">系统未检测到已安装的 PHP-FPM</span><div style="font-size:12px;color:#999;margin-top:5px">请手动通过 apt 安装所需版本</div>');
            }
        }).catch(() => $('#php-status').text('获取失败'));

        // Database
        fetch(apiBase + "/api/db/status").then(r => r.json()).then(data => {
            var el = $('#db-status');
            var bindDbEvents = function () {
                $('#btn-install-db').off('click').on('click', function () {
                    layer.prompt({ title: '请设置 MySQL root 密码', formType: 1 }, function (pass, index) {
                        layer.close(index);
                        if (!pass) return;
                        showInstallLog('db', "/api/db/install", "password=" + encodeURIComponent(pass), "安装完成", loadStatus);
                    });
                });
                $('#btn-set-db-pass').off('click').on('click', function () {
                    layer.prompt({ title: '旧密码（首次设置请留空，直接点确定）', formType: 1 }, function (old, index1) {
                        layer.close(index1);
                        layer.prompt({ title: '新密码', formType: 1 }, function (pass, index2) {
                            layer.close(index2);
                            if (!pass) return;
                            var body = "password=" + encodeURIComponent(pass) + "\nold_password=" + encodeURIComponent(old || "");
                            apiPost("/api/db/init", body, "密码已设置", function () { loadStatus(); });
                        });
                    });
                });
            };

            if (data.ok && data.databases && data.databases.length > 0) {
                var html = '';
                data.databases.forEach(db => {
                    var color = db.status === 'running' ? '#5FB878' : '#FFB800';
                    var icon = db.status === 'running' ? 'layui-icon-ok-circle' : 'layui-icon-about';
                    var typeLabel = db.type === 'system' ? '系统服务' : 'Docker容器';
                    var nameLabel = db.type === 'system' ? db.name.charAt(0).toUpperCase() + db.name.slice(1) : 'MySQL (Docker版)';

                    html += `<div style="margin-bottom:10px; padding-bottom:10px; border-bottom:1px solid #f6f6f6; last-child: border-bottom:0;">
                                <div style="color:${color}"><i class="layui-icon ${icon}"></i> <b>${nameLabel}</b> - ${db.status === 'running' ? '运行中' : '未运行'}</div>
                                <div style="margin-top:5px;font-size:12px;color:#666">类型: ${typeLabel}</div>`;

                    if (db.type === 'system' && db.status === 'running') {
                        var pmaPort = data.pma_port || '8082';
                        html += '<div style="margin-top:5px"><a href="http://' + window.location.hostname + ':' + pmaPort + '/" target="_blank" class="layui-btn layui-btn-xs layui-btn-normal">打开数据库管理</a> <button class="layui-btn layui-btn-xs layui-btn-warm" id="btn-set-db-pass">设置 root 密码</button></div>';
                    }
                    html += `</div>`;
                });
                el.html(html);
                bindDbEvents();
            } else {
                el.html('未发现数据库 <button class="layui-btn layui-btn-xs layui-btn-normal" id="btn-install-db">安装 Docker版数据库</button>');
                bindDbEvents();
            }
        }).catch(() => $('#db-status').text('获取失败'));
    }

    // --- Site Management ---
    table.render({
        elem: '#site-table',
        url: apiBase + '/api/sites',
        parseData: function (res) {
            var filteredData = (res || []).filter(function (item) {
                return item.name !== 'default';
            });
            $('#site-count').text(filteredData.length);
            $('#site-count-hero').text(filteredData.length);
            return {
                "code": 0,
                "msg": "",
                "count": filteredData.length,
                "data": filteredData
            };
        },
        cols: [[
            {
                field: 'name', title: '网站名称', width: 150, templet: function (d) {
                    var sslIcon = d.is_ssl ? ' <i class="layui-icon layui-icon-vercode" style="color:#5FB878; font-size:12px;" title="SSL已开启"></i>' : '';
                    return d.name + sslIcon;
                }
            },
            {
                field: 'engine', title: 'Web 服务器', width: 100, templet: function (d) {
                    if (d.engine === 'apache') return '<span class="layui-badge layui-bg-orange">Apache</span>';
                    return '<span class="layui-badge layui-bg-green">Nginx</span>';
                }
            },
            { field: 'mode', title: '类型', width: 70, templet: function (d) { return d.mode === 'domain' ? '域名' : '端口'; } },
            {
                field: 'port', title: '监听端口', width: 110, templet: function (d) {
                    if (d.port) {
                        return d.port.split(',')
                            .map(p => p.trim())
                            .filter(p => p !== '')
                            .map(p => `<span class="layui-badge layui-bg-gray">${p}</span>`)
                            .join(' ');
                    }
                    return '-';
                }
            },
            {
                field: 'php', title: 'PHP版本', width: 90, templet: function (d) {
                    if (d.php === '-') return '-';
                    return `<span class="layui-badge layui-bg-blue" style="background-color: var(--primary-blue) !important;">${d.php}</span>`;
                }
            },
            { field: 'root', title: '根目录', minWidth: 150 },
            {
                field: 'enabled', title: '状态', width: 90, templet: function (d) {
                    return d.enabled ? '<span class="layui-badge layui-bg-green">已启用</span>' : '<span class="layui-badge layui-bg-orange">已停用</span>';
                }
            },
            { fixed: 'right', title: '操作', toolbar: '#site-bar', minWidth: 280 }
        ]],
        page: false,
        height: 'full-150', // Optimized offset further after breadcrumb removal
        text: { none: '暂无网站配置' }
    });

    // --- Site Filter Logic ---
    $('#search-sites').on('input', function () {
        var val = $(this).val().toLowerCase();
        // Use jQuery to show/hide rows in the currently rendered table body
        $('#site-table').next().find('.layui-table-body tbody tr').each(function () {
            var text = $(this).text().toLowerCase();
            $(this).toggle(text.indexOf(val) > -1);
        });
    });

    table.on('tool(site-table)', function (obj) {
        var data = obj.data;
        if (obj.event === 'del') {
            layer.confirm('确定删除网站 ' + data.name + '?', function (index) {
                layer.close(index);
                apiPost("/api/sites/delete", "name=" + encodeURIComponent(data.name), "删除成功", function () { reloadSites(); });
            });
        } else if (obj.event === 'edit-port') {
            openEditPortModal(data);
        } else if (obj.event === 'enable') {
            apiPost("/api/sites/enable", "name=" + encodeURIComponent(data.name), "已启用", function () { reloadSites(); });
        } else if (obj.event === 'disable') {
            apiPost("/api/sites/disable", "name=" + encodeURIComponent(data.name), "已停用", function () { reloadSites(); });
        }
    });

    $('#btn-refresh').click(function () { reloadSites(); });


    // --- General Settings ---
    function loadUploadLimit() {
        var loading = layer.load();
        fetch(apiBase + "/api/settings/get-upload-limit").then(r => r.json()).then(data => {
            layer.close(loading);
            $('#input-upload-limit').val(data.ok ? data.limit : "");
        }).catch(() => { layer.close(loading); layer.msg('获取配置失败'); });
    }

    $('#btn-save-upload-limit').click(function () {
        var val = $('#input-upload-limit').val();
        if (!val) { layer.msg('请输入限制值'); return; }
        apiPost("/api/settings/set-upload-limit", "limit=" + encodeURIComponent(val), "修改成功");
    });

    // --- PHP 管理（按版本）---
    var currentPhpVer = '82';

    function loadPhpPage() {
        $('[data-phpver]').each(function () {
            var active = String($(this).data('phpver')) === currentPhpVer;
            if (active) $(this).addClass('layui-btn-normal');
            else $(this).removeClass('layui-btn-normal');
        });
        // 启用开关
        fetch(apiBase + "/api/php/settings").then(r => r.json()).then(data => {
            var key = 'php' + currentPhpVer;
            $('#phpver-enable').prop('checked', data[key] !== false);
            form.render('checkbox');
        }).catch(function () {});
        // 扩展
        fetch(apiBase + "/api/php/extensions", { method: "POST", body: "version=" + currentPhpVer, headers: { "Content-Type": "text/plain" } })
            .then(r => r.json()).then(data => {
                var enabled = data.enabled || [];
                var html = '';
                (data.available || []).forEach(function (ext) {
                    var on = enabled.indexOf(ext) >= 0;
                    html += '<label style="display:flex;align-items:center;gap:6px;padding:5px 8px;border:1px solid #eee;border-radius:4px;cursor:pointer;font-size:13px;">'
                        + '<input type="checkbox" class="php-ext-cb" value="' + ext + '"' + (on ? ' checked' : '') + '> ' + ext + '</label>';
                });
                $('#php-ext-grid').html(html);
            }).catch(function () { $('#php-ext-grid').text('加载失败'); });
        // 参数
        fetch(apiBase + "/api/php/ini", { method: "POST", body: "version=" + currentPhpVer, headers: { "Content-Type": "text/plain" } })
            .then(r => r.json()).then(data => {
                form.val('form-php-ini2', data);
            }).catch(function () {});
    }

    $('[data-phpver]').click(function () {
        currentPhpVer = String($(this).data('phpver'));
        loadPhpPage();
    });

    form.on('switch(phpver-enable)', function (obj) {
        fetch(apiBase + "/api/php/settings").then(r => r.json()).then(data => {
            var key = 'php' + currentPhpVer;
            data[key] = obj.elem.checked;
            var body = "php82=" + (data.php82 !== false ? "true" : "false")
                + "\nphp83=" + (data.php83 !== false ? "true" : "false")
                + "\nphp84=" + (data.php84 !== false ? "true" : "false");
            apiPost("/api/php/settings/set", body, "已更新", function () { loadPhpPage(); });
        });
    });

    $('#php-ext-grid').on('change', '.php-ext-cb', function () {
        var body = "version=" + currentPhpVer + "\next=" + encodeURIComponent(this.value) + "\nenabled=" + (this.checked ? "true" : "false");
        apiPost("/api/php/extensions/set", body, "已更新", function () {});
    });

    $('#btn-save-php-ini2').click(function () {
        var f = form.val('form-php-ini2');
        var body = "version=" + currentPhpVer
            + "\nmemory_limit=" + encodeURIComponent(f.memory_limit || "")
            + "\nupload_max_filesize=" + encodeURIComponent(f.upload_max_filesize || "")
            + "\npost_max_size=" + encodeURIComponent(f.post_max_size || "")
            + "\nmax_execution_time=" + encodeURIComponent(f.max_execution_time || "");
        apiPost("/api/php/ini/set", body, "已保存", function () { loadPhpPage(); });
    });

    // --- 运行日志 ---
    var logAutoTimer = null;

    function loadLogs() {
        fetch(apiBase + "/api/logs").then(r => r.json()).then(data => {
            var sel = $('#select-log-file');
            var cur = sel.val();
            sel.empty();
            var has = false;
            (data.logs || []).forEach(function (l) {
                sel.append('<option value="' + l.name + '">' + l.name + ' (' + fmtSize(l.size) + ')</option>');
                has = true;
            });
            if (!has) sel.append('<option value="">暂无日志</option>');
            sel.val(cur || (data.logs && data.logs[0] ? data.logs[0].name : ''));
            if (sel.val()) viewLog(sel.val());
            else $('#log-content').text('暂无日志文件');
        }).catch(function () { $('#log-content').text('日志加载失败'); });
    }

    function fmtSize(bytes) {
        bytes = parseInt(bytes) || 0;
        if (bytes >= 1048576) return (bytes / 1048576).toFixed(1) + ' MB';
        if (bytes >= 1024) return (bytes / 1024).toFixed(1) + ' KB';
        return bytes + ' B';
    }

    function viewLog(name) {
        if (!name) return;
        fetch(apiBase + "/api/logs/get", { method: "POST", body: "name=" + encodeURIComponent(name), headers: { "Content-Type": "text/plain" } })
            .then(r => r.json()).then(data => {
                $('#log-content').text(data.content || '(空)');
            }).catch(function () { $('#log-content').text('读取失败'); });
    }

    $('#select-log-file').on('change', function () { viewLog(this.value); });
    $('#btn-refresh-log').click(function () { viewLog($('#select-log-file').val()); });
    $('#chk-auto-refresh').on('change', function () {
        if (this.checked) {
            logAutoTimer = setInterval(function () { viewLog($('#select-log-file').val()); }, 5000);
        } else {
            if (logAutoTimer) clearInterval(logAutoTimer);
        }
    });

    // --- Advanced Service Controls ---
    $('.btn-service-restart').click(function () {
        var type = $(this).data('type');
        var name = type === 'nginx' ? 'Nginx' : 'Apache';
        var $btn = $(this);
        var $icon = $btn.find('i');
        
        layer.confirm(`确定要重启 ${name} 服务吗？此操作可能会中断现有连接。`, { icon: 3, title: '服务运维提示' }, function (index) {
            layer.close(index);
            
            // Start spinning animation
            $icon.addClass('layui-anim layui-anim-rotate layui-anim-loop');
            
            apiPost("/api/web-server/restart", "type=" + type, name + " 重启成功", function() {
                // Stop spinning
                $icon.removeClass('layui-anim layui-anim-rotate layui-anim-loop');
                loadStatus(); // Refresh status
            });
        });
    });


    // --- Create Site Logic (Keep as is) ---
    // --- 常见 CMS 伪静态模板 ---
    var REWRITE_TEMPLATES = [
        { name: "通用前端控制器", nginx: "try_files $uri $uri/ /index.php?$query_string;", apache: "RewriteEngine On\nRewriteBase /\nRewriteCond %{REQUEST_FILENAME} !-f\nRewriteCond %{REQUEST_FILENAME} !-d\nRewriteRule . /index.php [L]" },
        { name: "WordPress", nginx: "try_files $uri $uri/ /index.php?$query_string;", apache: "RewriteEngine On\nRewriteBase /\nRewriteRule ^index\\.php$ - [L]\nRewriteCond %{REQUEST_FILENAME} !-f\nRewriteCond %{REQUEST_FILENAME} !-d\nRewriteRule . /index.php [L]" },
        { name: "Typecho", nginx: "try_files $uri $uri/ /index.php$request_uri;", apache: "RewriteEngine On\nRewriteBase /\nRewriteCond %{REQUEST_FILENAME} !-f\nRewriteCond %{REQUEST_FILENAME} !-d\nRewriteRule ^(.*)$ /index.php/$1 [L]" },
        { name: "ThinkPHP", nginx: "try_files $uri $uri/ /index.php?s=$uri&$args;", apache: "RewriteEngine On\nRewriteBase /\nRewriteCond %{REQUEST_FILENAME} !-f\nRewriteCond %{REQUEST_FILENAME} !-d\nRewriteRule ^(.*)$ index.php?s=$1 [QSA,PT,L]" },
        { name: "Laravel", nginx: "try_files $uri $uri/ /index.php?$query_string;", apache: "RewriteEngine On\nRewriteBase /\nRewriteRule ^ index.php [L]" },
        { name: "Z-BlogPHP", nginx: "if (-f $request_filename/index.html) { rewrite (.*) $1/index.html break; }\nif (-f $request_filename/index.php) { rewrite (.*) $1/index.php; }\nif (!-f $request_filename) { rewrite (.*) /index.php; }", apache: "RewriteEngine On\nRewriteBase /\nRewriteCond %{REQUEST_FILENAME} !-f\nRewriteCond %{REQUEST_FILENAME} !-d\nRewriteRule . /index.php [L]" },
        { name: "Discuz X", nginx: "rewrite ^([^\\.]*)/topic-(.+)\\.html$ $1/portal.php?mod=topic&topic=$2 last;\nrewrite ^([^\\.]*)/article-([0-9]+)-([0-9]+)\\.html$ $1/portal.php?mod=view&aid=$2&page=$3 last;\nrewrite ^([^\\.]*)/forum-(\\w+)-([0-9]+)\\.html$ $1/forum.php?mod=forumdisplay&fid=$2&page=$3 last;\nrewrite ^([^\\.]*)/thread-([0-9]+)-([0-9]+)-([0-9]+)\\.html$ $1/forum.php?mod=viewthread&tid=$2&extra=page%3D$4&page=$3 last;\nrewrite ^([^\\.]*)/group-([0-9]+)-([0-9]+)\\.html$ $1/forum.php?mod=group&fid=$2&page=$3 last;\nrewrite ^([^\\.]*)/space-(username|uid)-(.+)\\.html$ $1/home.php?mod=space&$2=$3 last;\nif (!-e $request_filename) { return 404; }", apache: "RewriteEngine On\nRewriteBase /\nRewriteRule ^topic-(.+)\\.html$ portal.php?mod=topic&topic=$1 [L]\nRewriteRule ^article-([0-9]+)-([0-9]+)\\.html$ portal.php?mod=view&aid=$1&page=$2 [L]\nRewriteRule ^forum-(\\w+)-([0-9]+)\\.html$ forum.php?mod=forumdisplay&fid=$1&page=$2 [L]\nRewriteRule ^thread-([0-9]+)-([0-9]+)-([0-9]+)\\.html$ forum.php?mod=viewthread&tid=$1&extra=page%3D$3&page=$2 [L]\nRewriteRule ^group-([0-9]+)-([0-9]+)\\.html$ forum.php?mod=group&fid=$1&page=$2 [L]\nRewriteRule ^space-(username|uid)-(.+)\\.html$ home.php?mod=space&$1=$2 [L]" },
        { name: "帝国CMS", nginx: "rewrite ^([^\\.]*)/list-([0-9]+)-([0-9]+)\\.html$ $1/e/action/ListInfo/index.php?classid=$2&page=$3 last;\nrewrite ^([^\\.]*)/show-([0-9]+)-([0-9]+)\\.html$ $1/e/action/ShowInfo.php?classid=$2&id=$3 last;", apache: "RewriteEngine On\nRewriteBase /\nRewriteRule ^list-([0-9]+)-([0-9]+)\\.html$ e/action/ListInfo/index.php?classid=$1&page=$2 [L]\nRewriteRule ^show-([0-9]+)-([0-9]+)\\.html$ e/action/ShowInfo.php?classid=$1&id=$2 [L]" },
        { name: "Drupal", nginx: "try_files $uri /index.php?$query_string;", apache: "RewriteEngine On\nRewriteBase /\nRewriteCond %{REQUEST_FILENAME} !-f\nRewriteCond %{REQUEST_FILENAME} !-d\nRewriteRule ^(.*)$ index.php?q=$1 [L,QSA]" }
    ];

    function currentSiteEngine() {
        return ($('input[name=ws_type]:checked').val() || 'nginx');
    }

    function fillRewriteTemplate(name) {
        if (!name) return;
        var t = null;
        for (var i = 0; i < REWRITE_TEMPLATES.length; i++) {
            if (REWRITE_TEMPLATES[i].name === name) { t = REWRITE_TEMPLATES[i]; break; }
        }
        if (!t) return;
        $('#textarea-rewrite').val(t[currentSiteEngine()]);
    }

    function updateRewriteTip() {
        var eng = currentSiteEngine();
        $('#rewrite-tip').text(eng === 'nginx'
            ? 'Nginx 规则（将写入 location / 内）'
            : 'Apache mod_rewrite 规则（将写入 <Directory> 内，已自动启用 AllowOverride All）');
    }

    form.on('select(rewrite-template)', function (data) {
        fillRewriteTemplate(data.value);
        updateRewriteTip();
        if (data.value) layer.msg('已填充「' + data.value + '」规则', { icon: 1, time: 1200 });
    });

    // 兜底：原生 change（防止某些环境 layui select 未生效）
    $(document).on('change', '#select-rewrite-template', function () {
        var v = $(this).val();
        if (v) fillRewriteTemplate(v);
    });

    form.on('radio(ws_type)', function (data) {
        updateRewriteTip();
        var sel = $('#select-rewrite-template').val();
        if (sel) fillRewriteTemplate(sel);
    });

    $('#btn-create-site').click(function () {
        // Check Nginx and PHP prerequisites
        var checkLoading = layer.load(2);
        Promise.all([
            fetch(apiBase + "/api/nginx/status").then(r => r.json()),
            fetch(apiBase + "/api/apache/status").then(r => r.json()),
            fetch(apiBase + "/api/php/status").then(r => r.json())
        ]).then(results => {
            layer.close(checkLoading);
            var nginxData = results[0];
            var apacheData = results[1];
            var phpData = results[2];

            if ((!nginxData.installed && !apacheData.installed) || !phpData.installed || !phpData.versions || phpData.versions.length === 0) {
                var msg = "缺少必要运行环境，无法创建网站：<br><br>";
                if (!nginxData.installed && !apacheData.installed) msg += "- <b style='color:#FF5722'>未检测到 Web 服务器</b> (Nginx 和 Apache 均未安装)<br>";
                if (!phpData.installed || !phpData.versions || phpData.versions.length === 0) msg += "- <b style='color:#FF5722'>PHP 未就绪</b> (未检测到可用的 PHP-FPM 版本)<br>";

                layer.alert(msg, {
                    icon: 7,
                    title: '环境检测未通过',
                    btn: ['去安装配置', '取消'],
                    yes: function (index) {
                        layer.close(index);
                        // Optional: redirect to a manager app if path known
                        layer.msg('请确保系统环境中已正确部署 Nginx 和 PHP');
                    }
                });
                return;
            }

            // Populate PHP versions
            var phpSelect = $('#select-php-version');
            phpSelect.empty();
            phpData.versions.forEach(v => {
                var label = 'PHP ' + v.version + (v.running ? '' : ' (服务未启动)');
                phpSelect.append(`<option value="${v.version}">${label}</option>`);
            });

            // Environment OK, proceed to open dialog
            form.val('form-create-site', {
                "name": "", "mode": "port", "domain": "", "port": "80",
                "use_http": true, "use_https": false, "port_ssl": "443",
                "ws_type": window.currentWsType || "nginx",
                "php_version": phpData.versions[0].version,
                "root": "", "rewrite": ""
            });

            // 填充伪静态模板下拉
            var rewriteSel = $('#select-rewrite-template');
            rewriteSel.empty();
            rewriteSel.append('<option value="">不使用模板（手动填写下方规则）</option>');
            REWRITE_TEMPLATES.forEach(function (t) {
                rewriteSel.append('<option value="' + t.name + '">' + t.name + '</option>');
            });
            updateRewriteTip();
            form.render('select');

            // Handle server driver options availability
            $('input[name=ws_type][value=nginx]').attr('disabled', !nginxData.installed);
            $('input[name=ws_type][value=apache]').attr('disabled', !apacheData.installed);
            
            // Auto-fallback if the default driver is missing
            if (window.currentWsType === 'nginx' && !nginxData.installed && apacheData.installed) {
                form.val('form-create-site', { "ws_type": "apache" });
            } else if (window.currentWsType === 'apache' && !apacheData.installed && nginxData.installed) {
                form.val('form-create-site', { "ws_type": "nginx" });
            }

            form.render(); // Re-render to show disabled states
            
            $('input[name=mode][value=port]').prop('checked', true);
            form.render();
            updateCreateSiteVisibility("port");

            layer.open({
                type: 1, title: '新建网站', content: $('#tpl-create-site'), area: ['600px', '700px'],
                success: function () {
                    form.render();
                }
            });

        }).catch(err => {
            layer.close(checkLoading);
            layer.alert("环境检测失败，无法继续操作", { icon: 2 });
        });
    });

    // 绑定模式切换
    form.on('radio(site-mode)', function (data) {
        updateCreateSiteVisibility(data.value);
    });

    function updateCreateSiteVisibility(mode) {
        var $form = $('#tpl-create-site');
        if (mode === 'domain') {
            $form.find('#field-domain').show();
            $form.find('#field-port-group').hide();
        } else {
            $form.find('#field-domain').hide();
            $form.find('#field-port-group').show();
        }
    }

    // 域名输入时检测证书
    var certCheckTimer = null;
    $('#input-site-domain').on('input', function () {
        var domain = $(this).val().trim();
        var hint = $('#cert-check-hint');
        if (!domain) { hint.text(''); return; }
        clearTimeout(certCheckTimer);
        certCheckTimer = setTimeout(function () {
            fetch(apiBase + "/api/certs/check", { method: "POST", body: "domain=" + encodeURIComponent(domain), headers: { "Content-Type": "text/plain" } })
                .then(r => r.json())
                .then(d => {
                    if (d.has_cert) hint.html('<span style="color:#5FB878;">✓ 该域名已有证书，将自动启用 HTTPS</span>');
                    else hint.html('<span style="color:#FFB800;">⚠ 该域名暂无证书，请先到「证书管理」申请（支持 *.域名）</span>');
                })
                .catch(function () { hint.text('证书检测失败'); });
        }, 500);
    });

    form.on('submit(submit-create-site)', function (data) {
        var field = data.field;
        var mode = field.mode;
        var body = "mode=" + mode + "\nroot=" + field.root;
        if (field.name) body += "\nname=" + encodeURIComponent(field.name);
        if (field.ws_type) body += "\nws_type=" + field.ws_type;

        var useHttp, useHttps, p, ph;
        if (mode === 'domain') {
            if (!field.domain) { layer.msg('请输入域名'); return false; }
            body += "\ndomain=" + field.domain;
            useHttp = true; useHttps = true; p = "80"; ph = "443";
        } else {
            useHttp = field.use_http === "on" || field.use_http === true;
            useHttps = field.use_https === "on" || field.use_https === true;
            p = field.port; ph = field.port_ssl;
            if (!useHttp && !useHttps) { layer.msg('请至少选择一个监听端口 (HTTP 或 HTTPS)'); return false; }
            if (useHttp && !p) { layer.msg('请输入HTTP端口'); return false; }
            if (useHttps && !ph) { layer.msg('请输入HTTPS端口'); return false; }
        }

        body += "\nuse_http=" + (useHttp ? "true" : "false");
        body += "\nuse_https=" + (useHttps ? "true" : "false");
        if (useHttp) body += "\nport=" + p;
        if (useHttps) body += "\nport_https=" + ph;

        body += "\nphp_version=" + field.php_version;
        if (field.rewrite) body += "\nrewrite=" + encodeURIComponent(field.rewrite);

        apiPost("/api/sites/create", body, "创建成功", function () {
            layer.closeAll('page');
            reloadSites();
        });
        return false;
    });

    // --- Edit Port Logic ---
    function openEditPortModal(site) {
        form.val('form-edit-port', { "site_name": site.name, "port": "", "port_https": "" });
        var ports = (site.port || "").split(",");
        var httpPort = "", httpsPort = "";
        ports.forEach(function (p) {
            p = p.trim();
            if (p === "443" || p === "8443" || p === "2931") httpsPort = p;
            else if (!httpPort) httpPort = p;
            else if (!httpsPort) httpsPort = p;
        });
        form.val('form-edit-port', { "port": httpPort, "port_https": httpsPort });

        layer.open({ type: 1, title: '修改端口 - ' + site.name, content: $('#tpl-edit-port'), area: ['400px', '300px'] });
    }

    form.on('submit(submit-edit-port)', function (data) {
        var f = data.field;
        if (!f.port) { layer.msg('请输入HTTP端口'); return false; }
        var body = "name=" + encodeURIComponent(f.site_name) + "\nport=" + f.port;
        if (f.port_https) body += "\nport_https=" + f.port_https;

        apiPost("/api/sites/update-port", body, "修改成功", function () {
            layer.closeAll('page');
            reloadSites();
        });
        return false;
    });

    // --- Directory Selector ---
    var currentDirInputId = "";
    var dirSelectorIndex;
    $('#btn-browse-root').click(function () {
        currentDirInputId = "input-root-path";
        openDirSelector($('#input-root-path').val());
    });

    function openDirSelector(initialPath) {
        loadDirs(initialPath || "/");
        dirSelectorIndex = layer.open({ type: 1, title: '选择目录', content: $('#tpl-dir-selector'), area: ['500px', '400px'] });
    }

    $('#btn-dir-up').click(function () {
        var current = $('#dir-selector-current').val();
        var parent = current.replace(/[^/]+\/?$/, "");
        if (!parent) parent = "/";
        loadDirs(parent);
    });

    $('#btn-dir-confirm').click(function () {
        var selected = $('#dir-selector-current').val();
        if (currentDirInputId) $('#' + currentDirInputId).val(selected);
        if (dirSelectorIndex) layer.close(dirSelectorIndex);
    });

    function loadDirs(path) {
        $('#dir-selector-current').val(path);
        $('#dir-list-container').html('<div class="layui-icon layui-icon-loading"> 加载中...</div>');
        fetch(apiBase + "/api/fs/list", { method: "POST", body: path }).then(r => r.json()).then(data => {
            if (!data.ok) { $('#dir-list-container').text("错误: " + data.error); return; }
            $('#dir-selector-current').val(data.current);
            var html = "";
            if (data.dirs) {
                data.dirs.forEach(d => {
                    html += `<div class="dir-item" style="padding:5px; cursor:pointer; border-bottom:1px solid #f0f0f0;"><i class="layui-icon layui-icon-folder"></i> ${d}</div>`;
                });
            } else { html = "<div style='padding:10px; color:#999'>无子目录</div>"; }
            $('#dir-list-container').html(html);
            $('#dir-list-container .dir-item').click(function () {
                var name = $(this).text().trim();
                var cur = $('#dir-selector-current').val();
                loadDirs(cur.replace(/\/?$/, "/") + name);
            });
        }).catch(() => $('#dir-list-container').text("加载失败"));
    }

    // --- Proxy Management ---
    function reloadProxies() {
        table.reload('proxy-table');
    }

    table.render({
        elem: '#proxy-table',
        url: apiBase + '/api/proxies',
        parseData: function (res) {
            if (res) {
                $('#proxy-count').text(res.length || 0);
            }
            return {
                "code": 0,
                "msg": "",
                "count": res ? res.length : 0,
                "data": res || []
            };
        },
        cols: [[
            { field: 'name', title: '规则名称', width: 150 },
            {
                title: '来源 (监听)', width: 180, templet: function (d) {
                    var proto = (d.sourceProtocol || 'http').toUpperCase();
                    var color = proto === 'HTTPS' ? 'layui-bg-blue' : 'layui-bg-gray';
                    return `<span class="layui-badge ${color}">${proto}</span> :${d.sourcePort}`;
                }
            },
            {
                field: 'domains', title: '来源域名', minWidth: 200, templet: function (d) {
                    if (!d.domains) return '-';
                    return d.domains.map(dom => `<span class="layui-badge layui-bg-gray" style="margin-right:5px">${dom}</span>`).join('');
                }
            },
            {
                title: '目标 (后端)', minWidth: 200, templet: function (d) {
                    var proto = (d.targetProtocol || 'http').toUpperCase();
                    return `${proto}://${d.targetHost}:${d.targetPort}`;
                }
            },
            {
                field: 'enable', title: '状态', width: 90, templet: function (d) {
                    return d.enable ? '<span class="layui-badge layui-bg-green">已启用</span>' : '<span class="layui-badge layui-bg-orange">已停用</span>';
                }
            },
            { fixed: 'right', title: '操作', toolbar: '#proxy-bar', width: 180 }
        ]],
        page: false,
        height: 'full-150',
        text: { none: '暂无反向代理规则' }
    });

    $('#search-proxies').on('input', function () {
        var val = $(this).val().toLowerCase();
        $('#proxy-table').next().find('.layui-table-body tbody tr').each(function () {
            var text = $(this).text().toLowerCase();
            $(this).toggle(text.indexOf(val) > -1);
        });
    });

    table.on('tool(proxy-table)', function (obj) {
        var data = obj.data;
        if (obj.event === 'del') {
            layer.confirm('确定删除规则 ' + data.name + '?', function (index) {
                layer.close(index);
                apiJSON("/api/proxies/" + data.id, "DELETE", null, "删除成功", reloadProxies);
            });
        } else if (obj.event === 'edit') {
            openProxyModal(data);
        } else if (obj.event === 'enable') {
            var updateData = Object.assign({}, data, { enable: true });
            apiJSON("/api/proxies/" + data.id, "PUT", updateData, "已启用", reloadProxies);
        } else if (obj.event === 'disable') {
            var updateData = Object.assign({}, data, { enable: false });
            apiJSON("/api/proxies/" + data.id, "PUT", updateData, "已停用", reloadProxies);
        }
    });

    $('#btn-refresh-proxies').click(function () { reloadProxies(); });

    $('#btn-create-proxy').click(function () {
        openProxyModal();
    });

    function openProxyModal(data) {
        var isEdit = !!data;
        form.val('form-proxy', {
            "id": isEdit ? data.id : "",
            "name": isEdit ? data.name : "",
            "sourceProtocol": isEdit ? (data.sourceProtocol || "http") : "http",
            "sourcePort": isEdit ? data.sourcePort : "",
            "domains": isEdit ? (data.domains ? data.domains.join(',') : "") : "",
            "targetProtocol": isEdit ? (data.targetProtocol || "http") : "http",
            "targetPort": isEdit ? data.targetPort : "",
            "targetHost": isEdit ? data.targetHost : "127.0.0.1",
            "preserveHost": isEdit ? data.preserveHost : true,
            "forceHttps": isEdit ? data.forceHttps : false,
            "hsts": isEdit ? data.hsts : false,
            "maxBodySize": isEdit ? data.maxBodySize : "",
            "allowIps": isEdit ? (data.allowIps ? data.allowIps.join('\n') : "") : "",
            "blockIps": isEdit ? (data.blockIps ? data.blockIps.join('\n') : "") : "",
            "removeHeaders": isEdit ? (data.removeHeaders ? data.removeHeaders.join('\n') : "") : "",
            "setHeaders": isEdit ? (data.setHeaders ? Object.keys(data.setHeaders).map(k => k + ": " + data.setHeaders[k]).join('\n') : "") : ""
        });
        form.render();

        layer.open({
            type: 1,
            title: isEdit ? '编辑代理规则' : '添加代理规则',
            content: $('#tpl-proxy-modal'),
            area: ['600px', '700px']
        });
    }

    form.on('submit(submit-proxy)', function (data) {
        var field = data.field;
        var rule = {
            name: field.name,
            enable: true,
            sourceProtocol: field.sourceProtocol,
            sourcePort: field.sourcePort,
            domains: field.domains.split(',').map(s => s.trim()).filter(s => s !== ""),
            targetProtocol: field.targetProtocol,
            targetHost: field.targetHost,
            targetPort: field.targetPort,
            preserveHost: field.preserveHost === "on" || field.preserveHost === true,
            forceHttps: field.forceHttps === "on" || field.forceHttps === true,
            hsts: field.hsts === "on" || field.hsts === true,
            maxBodySize: field.maxBodySize ? parseInt(field.maxBodySize) : 0,
            allowIps: field.allowIps.split('\n').map(s => s.trim()).filter(s => s !== ""),
            blockIps: field.blockIps.split('\n').map(s => s.trim()).filter(s => s !== ""),
            removeHeaders: field.removeHeaders.split('\n').map(s => s.trim()).filter(s => s !== ""),
            setHeaders: (function () {
                var headers = {};
                field.setHeaders.split('\n').forEach(line => {
                    var idx = line.indexOf(':');
                    if (idx > 0) {
                        var k = line.substring(0, idx).trim();
                        var v = line.substring(idx + 1).trim();
                        if (k) headers[k] = v;
                    }
                });
                return headers;
            })()
        };

        if (field.id) {
            rule.id = field.id;
            apiJSON("/api/proxies/" + field.id, "PUT", rule, "保存成功", function () {
                layer.closeAll('page');
                reloadProxies();
            });
        } else {
            apiJSON("/api/proxies", "POST", rule, "添加成功", function () {
                layer.closeAll('page');
                reloadProxies();
            });
        }
        return false;
    });

    // --- Global Settings ---
    $('#btn-save-driver-settings').click(function () {
        var formData = form.val('form-driver-settings');
        var newType = formData.ws_type;

        var doSave = function () {
            apiJSON("/api/web-server/set-type", "POST", { type: newType }, "设置已更新", function () {
                loadStatus();
                layer.alert(`Web 服务器驱动已切换为 <b>${newType === 'apache' ? 'Apache' : 'Nginx'}</b>。<br><br>注意：切换驱动仅影响新创建的网站。现有网站配置不会自动迁移，您可能需要手动调整或重新创建站点。`, { icon: 1, title: '设置成功' });
            });
        };

        if (newType === 'apache') {
            // Pre-check Apache health before switching
            var loading = layer.load(2);
            fetch(apiBase + "/api/apache/status").then(r => r.json()).then(data => {
                layer.close(loading);
                if (data.installed) {
                    var missing = [];
                    if (data.modules) {
                        if (!data.modules.rewrite) missing.push('rewrite');
                        if (!data.modules.proxy_fcgi) missing.push('proxy_fcgi');
                    }
                    if (missing.length > 0) {
                        layer.confirm(`检测到 Apache 必要组件（<b>${missing.join(', ')}</b>）缺失，这可能导致站点运行异常。<br><br><b>确定要强制切换吗？</b>`, { icon: 0, title: '环境风险预警', btn: ['确认切换', '先去修复'] }, function (index) {
                            layer.close(index);
                            doSave();
                        });
                    } else {
                        doSave();
                    }
                } else {
                    layer.confirm('系统中尚未检测到 Apache 服务，确定要切换吗？', { icon: 7, title: '预警' }, function (index) {
                        layer.close(index);
                        doSave();
                    });
                }
            }).catch(() => {
                layer.close(loading);
                doSave();
            });
        } else {
            doSave();
        }
    });

    // --- Certificate Management ---
    function reloadCerts() { table.reload('cert-table'); }

    table.render({
        elem: '#cert-table',
        url: apiBase + '/api/certs',
        parseData: function (res) {
            var data = (res || []);
            $('#cert-count').text(data.length);
            return { "code": 0, "msg": "", "count": data.length, "data": data };
        },
        cols: [[
            { field: 'domain', title: '域名', minWidth: 170 },
            { field: 'provider', title: 'DNS 服务商', width: 120 },
            { field: 'status', title: '状态', width: 100, templet: function (d) {
                if (d.status === 'failed') return '<span class="layui-badge">失败</span>';
                return '<span class="layui-badge layui-bg-green">已签发</span>';
            }},
            { field: 'expiry', title: '到期时间 / 失败原因', minWidth: 260, templet: function (d) {
                if (d.status === 'failed') return '<span style="color:#FF5722;font-size:12px;" title="' + (d.error || '') + '">' + (d.error || '签发失败') + '</span>';
                return d.expiry || '-';
            }}
        ]],
        page: false,
        text: { none: '暂无证书，点击「申请证书」开始' }
    });

    $('#btn-apply-cert').click(function () {
        layer.open({ type: 1, title: '申请证书', content: $('#tpl-apply-cert'), area: ['520px', '520px'] });
    });

    var certLogTimer = null;
    function pollCertLog(domain) {
        fetch(apiBase + "/api/certs/log", { method: "POST", body: "domain=" + encodeURIComponent(domain), headers: { "Content-Type": "text/plain" } })
            .then(r => r.json())
            .then(d => {
                var box = $('#cert-log-box');
                if (d.log) box.text(d.log);
                box.scrollTop(box[0].scrollHeight);
                if (d.done) {
                    if (d.result === 'success') layer.msg('签发成功', { icon: 1 });
                    else layer.msg('签发失败，请看日志', { icon: 2 });
                    setTimeout(function () { layer.closeAll('page'); reloadCerts(); }, 1200);
                } else {
                    certLogTimer = setTimeout(function () { pollCertLog(domain); }, 2000);
                }
            })
            .catch(function () {
                certLogTimer = setTimeout(function () { pollCertLog(domain); }, 2000);
            });
    }

    form.on('submit(submit-apply-cert)', function (data) {
        var f = data.field;
        var domain = f.domain;
        var body = "domain=" + encodeURIComponent(domain)
            + "\nprovider=" + f.provider
            + "\nemail=" + encodeURIComponent(f.email || "")
            + "\nkey=" + encodeURIComponent(f.key || "")
            + "\nsecret=" + encodeURIComponent(f.secret || "");
        var loading = layer.load(2, { shade: [0.2, '#000'] });
        fetch(apiBase + "/api/certs/apply", { method: "POST", body: body, headers: { "Content-Type": "text/plain" } })
            .then(r => r.json())
            .then(d => {
                layer.close(loading);
                if (!d.ok) { layer.alert('启动失败: ' + (d.error || '未知错误'), { icon: 2 }); return; }
                layer.closeAll('page');
                layer.open({ type: 1, title: '签发中 - ' + domain, content: $('#tpl-cert-log'), area: ['640px', '480px'], shadeClose: false });
                $('#cert-log-box').text('正在启动签发...');
                pollCertLog(domain);
            })
            .catch(err => { layer.close(loading); layer.alert('请求失败: ' + err.message, { icon: 2 }); });
        return false;
    });

    $('#btn-renew-certs').click(function () {
        apiPost("/api/certs/renew", "", "续期完成", function () { reloadCerts(); });
    });

    $('#btn-refresh-certs').click(function () { reloadCerts(); });

    // --- Initialize ---
    switchTab('system'); // Clear state and show default tab

    // --- Help Center ---
    $('#btn-help').click(function () {
        var helpHtml = `
      <div style="padding: 25px; line-height: 1.6; color: #333;">
          <h2 style="font-weight: 800; margin-bottom: 20px; color: var(--primary-blue);">飞牛建站 使用指南</h2>
          
          <h3 style="font-weight: 700; margin-bottom: 10px;"><i class="layui-icon layui-icon-home"></i> 1. 系统概览</h3>
          <p style="margin-bottom: 15px; color: #666;">在概览页面，您可以查看已安装网站总数。下方提供 Nginx 和 PHP 的运行状态检查。系统会自动检测已安装的 PHP-FPM 版本并列出其状态。</p>
          
          <h3 style="font-weight: 700; margin-bottom: 10px;"><i class="layui-icon layui-icon-website"></i> 2. 网站管理</h3>
          <ul style="margin-bottom: 15px; padding-left: 20px; list-style-type: disc; color: #666;">
              <li><b>端口模式</b>：适用于本地测试或内网通过 IP:Port 访问。</li>
              <li><b>域名模式</b>：输入域名即可关联 Nginx 配置，适合映射公网访问。</li>
              <li><b>PHP 版本选择</b>：创建网站时，可以从系统中检测到的 PHP 版本中选择该网站使用的引擎版本。</li>
              <li><b>一键修复权限</b>：若网站提示 403 Forbidden，请在操作中选择“修复权限”，系统将自动匹配 www-data 用户。</li>
          </ul>

          <h3 style="font-weight: 700; margin-bottom: 10px;"><i class="layui-icon layui-icon-set"></i> 4. 数据库安全</h3>
          <p style="margin-bottom: 15px; color: #666;">为了防止实例冲突，本面板为数据库容器分配了唯一的 <b>实例 ID</b>。此 ID 持久化存储，确保面板仅管理由其自身创建的容器环境，数据目录位于 /opt/webserver/db 目录下。</p>

          <div style="margin-top: 30px; padding: 15px; background: #f8f8f8; border-radius: 12px; font-size: 13px; color: #999;">
              提示：若需修改全站 Nginx 上传通道限制，还需在具体的 PHP 内部限制（upload_max_filesize）进行管理。
          </div>
      </div>
      `;
        layer.open({
            type: 1,
            title: false, // Hide default title for a cleaner look
            area: ['650px', '550px'],
            shadeClose: true,
            content: helpHtml,
            skin: 'layui-layer-rim', // Added border for better contrast
            style: 'border-radius: 16px; overflow: hidden;'
        });
    });

    // --- External Trigger for Rebranding verification ---
    // --- Initial Load ---
    switchTab('system');
    reloadSites();

    console.log("飞牛建站 Initialized");

});
