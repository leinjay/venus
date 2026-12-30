import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { openInstalls, InstallError } from './venus-install.mjs';

const admin = { accountId: 'U000001', canCreate: true };
const user = { accountId: 'U000002', canCreate: false };
const stranger = { accountId: 'U000003', canCreate: false };
const fields = values => new URLSearchParams(values);
function fixture(t) {
    const root = mkdtempSync(join(tmpdir(), 'venus-installs-'));
    let service = openInstalls(root);
    t.after(() => { service.close(); rmSync(root, { recursive: true }); });
    return {
        get service() { return service; },
        restart() { service.close(); service = openInstalls(root); },
        publish(day) {
            const file = join(root, 'temp.ipa');
            writeFileSync(file, 'test package ' + day);
            const id = service.publish(file, '2026122' + day + '.1200.r');
            rmSync(file);
            return id;
        },
        count: () => readdirSync(join(root, 'packages')).length
    };
}

test('a delayed request survives restart and catalogue rotation and requires the recipient and downgrade confirmation', t => {
    const f = fixture(t);
    const pkg = f.publish(1);
    const send = fields({ action: 'request', target: user.accountId, package: pkg });
    assert.throws(() => f.service.command(user, send, () => true), { status: 403 });
    assert.throws(() => f.service.command(admin, send, () => false), { status: 409 });
    const { id, version } = f.service.command(admin, send, () => true).requests[0];
    assert.equal(f.service.claim(), undefined);
    assert.equal(f.service.list(stranger).requests.length, 0);
    f.publish(2); f.publish(3); f.publish(4);
    f.restart();
    assert.equal(f.count(), 3);
    assert.equal(f.service.list(user).requests[0].status, 'pending');
    assert.equal(readFileSync(f.service.pin(id), 'utf8'), 'test package 1');
    const approve = fields({ action: 'approve', id, package: pkg, proof: randomUUID().toUpperCase(), current: '20261224.1200.r' });
    assert.throws(() => f.service.command(admin, approve), { status: 403 });
    assert.throws(() => f.service.command(user, approve), { status: 409 });
    approve.set('confirmOlder', version);
    f.service.command(user, approve);
    const job = f.service.claim();
    assert.equal(job.package, pkg);
    assert.equal(f.service.claim(), undefined);
    f.service.finish(job.id, 'queued', 'offline');
    f.restart();
    assert.equal(f.service.claim().id, id);
    f.service.finish(id, 'installed');
    assert.throws(() => readFileSync(f.service.pin(id)), { code: 'ENOENT' });
    assert.equal(f.service.list(user).requests[0].status, 'installed');
    assert.equal('proof' in f.service.list(admin).requests[0], false);
    assert.throws(() => f.service.command(user, approve), InstallError);
});

test('self-install skips approval, interrupted installs require a new proof, only administrators may build', t => {
    const f = fixture(t);
    const pkg = f.publish(1);
    const build = fields({action: 'build'});
    assert.throws(() => f.service.command(user, build), {status: 403});
    f.service.command(admin, build);
    assert.throws(() => f.service.command(admin, build), {status: 409});
    f.service.finish(f.service.claim().id, 'published');
    const install = fields({action: 'self', package: pkg, current: '20261220.1200.r', proof: randomUUID().toUpperCase()});
    f.service.command(user, install);
    const job = f.service.claim();
    assert.equal(job.owner, user.accountId);
    assert.equal(job.status, 'queued');
    f.restart();
    f.service.recover();
    assert.equal(f.service.claim(), undefined);
    assert.equal(f.service.list(user).requests[0].status, 'failed');
    install.set('action', 'retry');
    install.set('id', job.id);
    install.set('proof', randomUUID().toUpperCase());
    f.service.command(user, install);
    assert.equal(f.service.claim().proof, install.get('proof'));
});
