# systemd inventory

Totals: units=29, code references=122, control lines=4

## Units

| Component | Unit file | Type= | ExecStart= | Requires/After= |
| --- | --- | --- | --- | --- |
| pve-cluster | debian/pve-cluster.service | forking | /usr/bin/pmxcfs | network.target sys-fs-fuse-connections.mount time-sync.target rrdcached.service |
| pve-container | src/pve-container-debug@.service | simple | /usr/bin/lxc-start -F -n %i -o /dev/stderr -l DEBUG | lxc.service |
| pve-container | src/pve-container@.service | simple | /usr/bin/lxc-start -F -n %i | lxc.service |
| pve-container | src/test/test-opensuse-001/usr/lib/systemd/system/container-getty@.service | idle | -/sbin/agetty --noclear --keep-baud lxc/tty%I 115200,38400,9600 $TERM | systemd-user-sessions.service plymouth-quit-wait.service rc-local.service |
| pve-container | src/test/test-opensuse-003/usr/lib/systemd/system/container-getty@.service | idle | -/sbin/agetty --noclear --keep-baud lxc/tty%I 115200,38400,9600 $TERM | systemd-user-sessions.service plymouth-quit-wait.service rc-local.service |
| pve-container | src/test/test-opensuse-004/usr/lib/systemd/system/container-getty@.service | idle | -/sbin/agetty -o '-p -- \\u' --noclear --keep-baud pts/%I 115200,38400,9600 $TER | systemd-user-sessions.service plymouth-quit-wait.service rc-local.service |
| pve-container | src/test/test-opensuse-005/usr/lib/systemd/system/container-getty@.service | idle | -/sbin/agetty -o '-p -- \\u' --noclear --keep-baud pts/%I 115200,38400,9600 $TER | systemd-user-sessions.service plymouth-quit-wait.service rc-local.service |
| pve-container | src/test/test-opensuse-slowroll-001/usr/lib/systemd/system/container-getty@.service | idle | -/sbin/agetty --noclear --keep-baud lxc/tty%I 115200,38400,9600 $TERM | systemd-user-sessions.service plymouth-quit-wait.service rc-local.service |
| pve-firewall | debian/pve-firewall.service | forking | /usr/sbin/pve-firewall start | pvefw-logger.service pve-cluster.service network.target systemd-modules-load.service |
| pve-firewall | debian/pvefw-logger.service | forking | /usr/sbin/pvefw-logger | local-fs.target |
| pve-ha-manager | debian/pve-ha-crm.service | forking | /usr/sbin/pve-ha-crm start | pve-cluster.service corosync.service pvedaemon.service watchdog-mux.service syslog.service |
| pve-ha-manager | debian/pve-ha-lrm.service | forking | /usr/sbin/pve-ha-lrm start | corosync.service lxc.service pve-cluster.service pve-ha-crm.service pve-storage.target pvedaemon.service pveproxy.service ssh.service syslog.service watchdog-mux.service |
| pve-ha-manager | debian/watchdog-mux.service |  | /usr/sbin/watchdog-mux |  |
| pve-manager | services/pve-daily-update.service | oneshot | /usr/bin/pveupdate | network-online.target pve-cluster.service |
| pve-manager | services/pve-daily-update.timer |  |  |  |
| pve-manager | services/pve-firewall-commit.service | oneshot | /usr/share/pve-manager/helpers/pve-firewall-commit | corosync.service |
| pve-manager | services/pve-guests.service | oneshot | /usr/bin/pvesh --nooutput create /nodes/localhost/startall | pveproxy.service pvestatd.service spiceproxy.service pve-firewall.service lxc.service pve-ha-crm.service pve-ha-lrm.service |
| pve-manager | services/pve-sdn-commit.service | oneshot | /usr/share/pve-manager/helpers/pve-sdn-commit | frr.service network.target corosync.service |
| pve-manager | services/pve-storage.target |  |  | remote-fs.target ceph.target ceph-mon.target ceph-osd.target ceph-mds.target ceph-mgr.target glusterd.service open-iscsi.service |
| pve-manager | services/pvebanner.service | oneshot | /usr/bin/pvebanner | local-fs.target |
| pve-manager | services/pvedaemon.service | forking | /usr/bin/pvedaemon start | corosync.service pve-cluster.service |
| pve-manager | services/pvenetcommit.service | oneshot | sh -c 'if [ -f ${FN}.new ]; then mv ${FN}.new ${FN}; fi' | local-fs.target |
| pve-manager | services/pveproxy.service | forking | /usr/bin/pveproxy start | pve-storage.target pve-cluster.service pvedaemon.service ssh.service |
| pve-manager | services/pvescheduler.service | forking | /usr/bin/pvescheduler start | pve-cluster.service pve-guests.service pve-storage.target |
| pve-manager | services/pvestatd.service | forking | /usr/bin/pvestatd start | pve-cluster.service pvenetcommit.service |
| pve-manager | services/spiceproxy.service | forking | /usr/bin/spiceproxy start | pveproxy.service |
| qemu-server | src/qmeventd/qmeventd.service | forking | /usr/sbin/qmeventd /var/run/qmeventd.sock |  |
| qemu-server | src/query-machine-capabilities/pve-query-machine-capabilities.service | oneshot | /usr/libexec/qemu-server/query-machine-capabilities |  |
| qemu-server | src/usr/pve-dbus-vmstate@.service | notify | /usr/libexec/qemu-server/dbus-vmstate %i | dbus.socket dbus.socket |

## Code references

| Component | File | Line | Match |
| --- | --- | --- | --- |
| proxmox-ve | debian/control | 21 | systemd-sysv, |
| pve-cluster | src/PVE/API2/ClusterConfig.pm | 159 | PVE::Tools::run_command('systemctl restart corosync pve-cluster'); |
| pve-cluster | src/PVE/CLI/pvecm.pm | 279 | [@$ssh_cluster_cmd, '--', 'systemctl', 'start', 'corosync-qdevice'], |
| pve-cluster | src/PVE/CLI/pvecm.pm | 283 | [@$ssh_cluster_cmd, '--', 'systemctl', 'enable', 'corosync-qdevice'], |
| pve-cluster | src/PVE/CLI/pvecm.pm | 343 | run_command([@$ssh_cluster_cmd, '--', 'systemctl', 'stop', 'corosync-qdevice']); |
| pve-cluster | src/PVE/CLI/pvecm.pm | 344 | run_command([@$ssh_cluster_cmd, '--', 'systemctl', 'disable', 'corosync-qdevice']); |
| pve-cluster | src/PVE/CLI/pvecm.pm | 740 | [@$ssh, 'systemctl', 'reload-or-restart', 'pveproxy'], |
| pve-cluster | src/PVE/CLI/pvecm.pm | 756 | die "Run 'pvecm updatecerts --force' and 'systemctl reload-or-restart pveproxy' on" |
| pve-cluster | src/PVE/Cluster/Setup.pm | 174 | PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'sshd']); |
| pve-cluster | src/PVE/Cluster/Setup.pm | 943 | my $cmd = ['systemctl', 'stop', 'pve-cluster']; |
| pve-cluster | src/PVE/Cluster/Setup.pm | 954 | $cmd = ['systemctl', 'start', 'corosync', 'pve-cluster']; |
| pve-cluster | src/PVE/Cluster/Setup.pm | 973 | PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'pvedaemon', 'pveproxy']); |
| pve-common | README.dev | 78 | libfile-chdir-perl lvm2 liblockfile-simple-perl libsystemd-dev \ |
| pve-common | src/PVE/Daemon.pm | 658 | PVE::Cmd::run(['systemctl', 'start', $self->{name}]); |
| pve-common | src/PVE/Daemon.pm | 710 | ['systemctl', $use_hup ? 'reload-or-restart' : 'restart', $self->{name}]); |
| pve-common | src/PVE/Daemon.pm | 766 | PVE::Cmd::run(['systemctl', 'stop', $self->{name}]); |
| pve-common | src/PVE/INotify.pm | 677 | # Deprecated: use PVE::Systemd::get_timezone() instead |
| pve-common | src/PVE/INotify.pm | 688 | # Deprecated: use PVE::Systemd::set_timezone($timezone) instead |
| pve-common | src/PVE/Systemd.pm | 1 | package PVE::Systemd; |
| pve-common | src/PVE/Systemd.pm | 57 | my $service = $bus->get_service('org.freedesktop.systemd1'); |
| pve-common | src/PVE/Systemd.pm | 58 | my $if = $service->get_object('/org/freedesktop/systemd1', 'org.freedesktop.systemd1.Manager'); |
| pve-common | src/PVE/Systemd.pm | 109 | sub enter_systemd_scope { |
| pve-common | src/PVE/Systemd.pm | 210 | my $service = $bus->get_service('org.freedesktop.systemd1'); |
| pve-common | src/PVE/Systemd.pm | 211 | my $if = $service->get_object('/org/freedesktop/systemd1', 'org.freedesktop.systemd1.Manager'); |
| pve-common | src/PVE/Systemd.pm | 215 | $if = $service->get_object($unit_path, 'org.freedesktop.systemd1.Unit') |
| pve-common | src/PVE/Systemd.pm | 324 | This is a pure Perl reimplementation of systemd's C<sd_notify()> mechanism as defined in |
| pve-common | src/PVE/Systemd.pm | 325 | C<systemd/sd-daemon.h>, based on the example implementations in C<man 3 sd_notify>. Does not return |
| pve-common | src/PVE/Tools.pm | 888 | my $cmd = ['journalctl', '-o', 'short', '--no-pager']; |
| pve-container | debian/rules | 16 | dh_installsystemd -ppve-container --no-start --no-enable --no-restart-after-upgrade -r 'system-pve\x |
| pve-container | src/PVE/LXC.pm | 3222 | my $cmd = ['systemctl', 'start', "$base_unit\@$vmid"]; |
| pve-container | src/PVE/LXC/Setup.pm | 133 | $plugin->{host_timezone} = PVE::Systemd::get_timezone(); |
| pve-container | src/PVE/LXC/Setup/ArchLinux.pm | 41 | # 'systemctl enable systemd-networkd', since that's what we're configuring |
| pve-container | src/PVE/LXC/Setup/Base.pm | 605 | # libsystemd-shared<version>.so linked with /sbin/init |
| pve-container | src/PVE/LXC/Setup/Base.pm | 623 | if ($line =~ /libsystemd-shared-(\d+)(?:[-_.][a-zA-Z0-9]+)*\.so:?$/) { |
| pve-container | src/pve-container-stop-wrapper | 13 | exec {'systemctl'} 'systemctl', '--no-block', 'restart', "pve-container\@${vmid}.service"; |
| pve-container | src/pve-container-stop-wrapper | 15 | # stop if called via "systemctl stop lxc@ID" |
| pve-firewall | debian/postinst | 10 | systemctl --system daemon-reload >/dev/null \|\| true |
| pve-firewall | debian/rules | 10 | dh_installsystemd --name pvefw-logger pvefw-logger.service |
| pve-firewall | debian/rules | 11 | dh_installsystemd --name pve-firewall --no-stop-on-upgrade --no-restart-after-upgrade pve-firewall.s |
| pve-firewall | src/PVE/Firewall.pm | 5552 | run_command([qw(systemctl try-reload-or-restart pvefw-logger.service)]); |
| pve-ha-manager | debian/lintian-overrides | 2 | pve-ha-manager: maintainer-script-calls-systemctl * |
| pve-ha-manager | debian/pve-ha-manager.postinst | 8 | if systemctl --quiet is-active pve-ha-lrm.service; then |
| pve-ha-manager | debian/pve-ha-manager.postinst | 12 | if systemctl --quiet is-active pve-ha-crm.service; then |
| pve-ha-manager | debian/rules | 37 | dh_installsystemd -ppve-ha-manager --name watchdog-mux --no-restart-after-upgrade --no-stop-on-upgra |
| pve-ha-manager | debian/rules | 39 | dh_installsystemd -ppve-ha-manager --name pve-ha-lrm pve-ha-lrm.service |
| pve-ha-manager | debian/rules | 40 | dh_installsystemd -ppve-ha-manager --name pve-ha-crm pve-ha-crm.service |
| pve-ha-manager | src/PVE/HA/Env/PVE2.pm | 132 | my $cmd = ['/bin/systemctl', '--full', 'list-jobs']; |
| pve-ha-manager | src/watchdog-mux.c | 48 | #define JOURNALCTL_BIN "/bin/journalctl" |
| pve-manager | PVE/API2/ACME.pm | 220 | PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'pveproxy']); |
| pve-manager | PVE/API2/ACME.pm | 305 | PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'pveproxy']); |
| pve-manager | PVE/API2/ACME.pm | 380 | PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'pveproxy']); |
| pve-manager | PVE/API2/Ceph/OSD.pm | 783 | '/bin/systemctl', 'show', "ceph-osd\@${osdid}.service", '--property', 'MainPID', |
| pve-manager | PVE/API2/Ceph/OSD.pm | 1124 | ['/bin/systemctl', 'disable', '--runtime', "ceph-osd\@${osdid}.service"], |
| pve-manager | PVE/API2/Certificates.pm | 153 | PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'pveproxy']); |
| pve-manager | PVE/API2/Certificates.pm | 202 | PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'pveproxy']); |
| pve-manager | PVE/API2/Nodes.pm | 1703 | eval { PVE::Cmd::run(['systemctl', 'try-restart', 'postfix.service']) }; |
| pve-manager | PVE/API2/Nodes.pm | 1753 | timezone => PVE::Systemd::get_timezone(), |
| pve-manager | PVE/API2/Nodes.pm | 1787 | PVE::Systemd::set_timezone($param->{timezone}); |
| pve-manager | PVE/API2/Services.pm | 69 | PVE::Tools::run_command(['systemctl', 'show', $service], outfunc => $parser); |
| pve-manager | PVE/API2/Services.pm | 112 | PVE::Tools::run_command(['systemctl', $cmd, $service]); |
| pve-manager | PVE/CLI/pve8to9.pm | 142 | run_command(['systemctl', 'is-enabled', "$unit"], %extra); |
| pve-manager | PVE/CLI/pve8to9.pm | 144 | run_command(['systemctl', 'is-active', "$unit"], %extra); |
| pve-manager | PVE/CLI/pveceph.pm | 317 | 'systemctl', 'try-reload-or-restart', 'pvedaemon.service', 'pveproxy.service', |
| pve-manager | PVE/Ceph/Services.pm | 148 | run_command(['/bin/systemctl', $action, $service]); |
| pve-manager | PVE/Ceph/Services.pm | 465 | # corresponding unit are not restartable via 'systemctl restart ceph-osd@N'. |
| pve-manager | bin/pve-cephx-rotate-service-keys | 3293 | log_step("  systemctl restart ceph-mon\@$mon->{id}"); |
| pve-manager | bin/pve-cephx-rotate-service-keys | 3372 | eval { node_run($mon->{node}, ['systemctl', 'reset-failed', "ceph-mon\@$mon->{id}"]) }; |
| pve-manager | bin/pve-cephx-rotate-service-keys | 3373 | node_run($mon->{node}, ['systemctl', 'restart', "ceph-mon\@$mon->{id}"]); |
| pve-manager | bin/pve-cephx-rotate-service-keys | 4746 | node_run($node, ['systemctl', 'stop', $unit]); |
| pve-manager | bin/pve-cephx-rotate-service-keys | 4779 | eval { node_run($node, ['systemctl', 'reset-failed', $unit]) }; |
| pve-manager | bin/pve-cephx-rotate-service-keys | 4780 | node_run($node, ['systemctl', 'start', $unit]); |
| pve-manager | bin/pveupdate | 157 | PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'pveproxy']); |
| pve-manager | configs/pve.logrotate | 12 | /bin/systemctl try-reload-or-restart pveproxy.service |
| pve-manager | configs/pve.logrotate | 13 | /bin/systemctl try-reload-or-restart spiceproxy.service |
| pve-manager | debian/postinst | 101 | if systemctl -q is-enabled "$UNIT" 2> /dev/null; then |
| pve-manager | debian/postinst | 171 | systemctl --system daemon-reload >/dev/null \|\| true |
| pve-manager | debian/postinst | 219 | if systemctl -q is-enabled "$unit"; then |
| pve-manager | test/CephKeyMigrationScript_test.pl | 7861 | $HOOKS->{node_command}->('node-a', ['systemctl', 'restart', 'ceph-osd@7'], 'osd.7'); |
| pve-manager | test/CephKeyMigrationScript_test.pl | 8177 | scalar(grep { /systemctl.*\brestart\b.*ceph-mon/ } @commands), |
| pve-manager | test/CephKeyMigrationScript_test.pl | 8390 | like($out, qr/systemctl restart ceph-mon\@tiebreaker/, 'and the restart to run there'); |
| pve-storage | src/PVE/API2/Disks/Directory.pm | 12 | use PVE::Systemd; |
| pve-storage | src/PVE/API2/Disks/Directory.pm | 147 | $storid = PVE::Systemd::unescape_unit($storid); |
| pve-storage | src/PVE/API2/Disks/Directory.pm | 216 | my $mountunitname = PVE::Systemd::escape_unit($path, 1) . ".mount"; |
| pve-storage | src/PVE/API2/Disks/Directory.pm | 318 | run_command(['systemctl', 'daemon-reload']); |
| pve-storage | src/PVE/API2/Disks/Directory.pm | 319 | run_command(['systemctl', 'enable', $mountunitname]); |
| pve-storage | src/PVE/API2/Disks/Directory.pm | 320 | run_command(['systemctl', 'start', $mountunitname]); |
| pve-storage | src/PVE/API2/Disks/Directory.pm | 381 | my $mountunitname = PVE::Systemd::escape_unit($path, 1) . ".mount"; |
| pve-storage | src/PVE/API2/Disks/Directory.pm | 400 | run_command(['systemctl', 'stop', $mountunitname]); |
| pve-storage | src/PVE/API2/Disks/Directory.pm | 401 | run_command(['systemctl', 'disable', $mountunitname]); |
| pve-storage | src/PVE/API2/Disks/ZFS.pm | 8 | use PVE::Systemd; |
| pve-storage | src/PVE/API2/Disks/ZFS.pm | 513 | 'zfs-import@' . PVE::Systemd::escape_unit($name, undef) . '.service'; |
| pve-storage | src/PVE/API2/Disks/ZFS.pm | 514 | $cmd = ['systemctl', 'enable', $importunit]; |
| pve-storage | src/PVE/API2/Disks/ZFS.pm | 624 | 'zfs-import@' . PVE::Systemd::escape_unit($name) . '.service'; |
| pve-storage | src/PVE/API2/Disks/ZFS.pm | 625 | run_command(['systemctl', 'disable', $importunit]); |
| pve-storage | src/PVE/Storage/CephFSPlugin.pm | 14 | use PVE::Systemd; |
| pve-storage | src/PVE/Storage/CephFSPlugin.pm | 67 | my $unit_fn = PVE::Systemd::escape_unit($where, 1) . ".mount"; |
| pve-storage | src/PVE/Storage/CephFSPlugin.pm | 73 | run_command(['systemctl', 'daemon-reload'], errmsg => "daemon-reload error") |
| pve-storage | src/PVE/Storage/CephFSPlugin.pm | 75 | run_command(['systemctl', 'start', $unit_fn], errmsg => "mount error"); |
| pve-storage | src/PVE/Storage/ESXiPlugin.pm | 14 | use PVE::Systemd; |
| pve-storage | src/PVE/Storage/ESXiPlugin.pm | 179 | return "pve-esxi-fuse-" . PVE::Systemd::escape_unit($storeid); |
| pve-storage | src/PVE/Storage/ESXiPlugin.pm | 186 | return PVE::Systemd::is_unit_active($scope_name_base . '.scope'); |
| pve-storage | src/PVE/Storage/ESXiPlugin.pm | 232 | PVE::Systemd::enter_systemd_scope( |
| pve-storage | src/PVE/Storage/ESXiPlugin.pm | 285 | eval { run_command(['/bin/systemctl', 'reset-failed', $scope], %silence_std_outs) }; |
| pve-storage | src/PVE/Storage/ESXiPlugin.pm | 286 | eval { run_command(['/bin/systemctl', 'stop', $scope], %silence_std_outs) }; |
| qemu-server | src/PVE/QemuServer.pm | 50 | use PVE::Systemd; |
| qemu-server | src/PVE/QemuServer.pm | 5623 | ['/bin/systemctl', 'reset-failed', "pve-dbus-vmstate\@$vmid.service"], |
| qemu-server | src/PVE/QemuServer.pm | 5627 | eval { run_command(['/bin/systemctl', 'reset-failed', "$vmid.scope"], %silence_std_outs) }; |
| qemu-server | src/PVE/QemuServer.pm | 5628 | eval { run_command(['/bin/systemctl', 'stop', "$vmid.scope"], %silence_std_outs) }; |
| qemu-server | src/PVE/QemuServer.pm | 5631 | PVE::Systemd::wait_for_unit_removed("$vmid.scope", 20); |
| qemu-server | src/PVE/QemuServer.pm | 5688 | '/bin/systemctl', 'kill', '--kill-whom=all', '--signal=KILL', "$vmid.scope", |
| qemu-server | src/PVE/QemuServer.pm | 5694 | PVE::Systemd::wait_for_unit_removed("$vmid.scope", 20); |
| qemu-server | src/PVE/QemuServer.pm | 5710 | PVE::Systemd::enter_systemd_scope($vmid, "Proxmox VE VM $vmid", |
| qemu-server | src/PVE/QemuServer/CGroup.pm | 8 | use PVE::Systemd; |
| qemu-server | src/PVE/QemuServer/CGroup.pm | 25 | PVE::Systemd::systemd_call(sub { |
| qemu-server | src/PVE/QemuServer/CPUConfig.pm | 1202 | . "systemctl status query-machine-capabilities\n"; |
| qemu-server | src/PVE/QemuServer/DBusVMState.pm | 10 | use PVE::Systemd; |
| qemu-server | src/PVE/QemuServer/DBusVMState.pm | 71 | eval { PVE::Tools::run_command(['systemctl', 'start', "pve-dbus-vmstate\@$vmid"]) }; |
| qemu-server | src/test/MigrationTest/QmMock.pm | 156 | if ($cmd eq '/bin/systemctl') { |
| qemu-server | src/test/MigrationTest/Shared.pm | 224 | our $systemd_module = Test::MockModule->new("PVE::Systemd"); |
| qemu-server | src/test/MigrationTest/Shared.pm | 229 | enter_systemd_scope => sub { |
| qemu-server | src/usr/dbus-vmstate | 18 | use PVE::Systemd; |
| qemu-server | src/usr/dbus-vmstate | 169 | PVE::Systemd::notify("READY=1\n"); |

## Package dependencies

| Component | Field line |
| --- | --- |
| proxmox-ve | systemd-sysv, |
| pve-cluster | systemd, |
| pve-ha-manager | systemd, |
| pve-manager | systemd, |
