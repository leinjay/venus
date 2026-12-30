// This block runs inside the existing account page, using its session and CSRF helper.
type InstallDirectory = {
    online: boolean; worker: string;
    packages: { id: string; version: string; bytes: number }[];
    requests: { id: string; owner: string; version: string; status: string; message: string }[];
};
let installBusy = false;
async function loadInstalls(form?: URLSearchParams) {
    if (installBusy) return;
    installBusy = true;
    button('install-build').disabled = button('install-refresh').disabled = true;
    try {
        const result = await api<InstallDirectory>('/installs', form);
        const packages = el('install-package') as HTMLSelectElement;
        const previous = packages.value;
        packages.replaceChildren(...result.packages.map(pkg =>
            new Option(pkg.version + ' · ' + (pkg.bytes / 1048576).toFixed(1) + ' MB', pkg.id)));
        if (result.packages.some(pkg => pkg.id === previous)) packages.value = previous;
        packages.disabled = !result.packages.length;
        status('install-message', result.online ? result.worker : '安装主机离线，已提交的请求会保留。');
        const names: Record<string, string> = {
            pending: '待对方同意', queued: '等待主机', installing: '处理中', installed: '已安装',
            published: '已发布', failed: '未完成', cancelled: '已取消'
        };
        el('install-requests').replaceChildren(...result.requests.map(job => {
            const row = item('div', '', 'row');
            const user = users.find(member => member.accountId === job.owner);
            row.append(item('span', [user ? nameOf(user) : job.owner, job.version || '编译当前代码',
                names[job.status], job.message].filter(Boolean).join(' · ')));
            if (['pending', 'queued', 'failed'].includes(job.status)) {
                const cancel = item('button', '取消请求', 'plain');
                cancel.onclick = () => loadInstalls(new URLSearchParams({ action: 'cancel', id: job.id }));
                row.append(cancel);
            }
            return row;
        }));
        if (result.requests.some(job => ['queued', 'installing'].includes(job.status))) {
            window.setTimeout(() => { if (!document.hidden) void loadInstalls(); }, 10000);
        }
    } catch (error) { status('install-message', problem(error), true); }
    finally {
        installBusy = false;
        button('install-build').disabled = button('install-refresh').disabled = false;
    }
}

function requestInstall(user: Member) {
    const packages = el('install-package') as HTMLSelectElement;
    if (!packages.value) {
        status('install-message', '请先编译并发布一个版本。', true);
        el('installations').scrollIntoView({block: 'center'});
        return;
    }
    const label = packages.selectedOptions[0].text;
    if (!confirm('向 ' + nameOf(user) + ' 发送 ' + label + ' 的安装请求？对方在 iPhone 上同意后开始安装。')) return;
    void loadInstalls(new URLSearchParams({ action: 'request', package: packages.value, target: user.accountId }));
    el('installations').scrollIntoView({block: 'center'});
}
