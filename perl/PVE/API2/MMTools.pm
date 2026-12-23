package PVE::API2::MMTools;

# Endpoints MasterMind sob /nodes/{node}/mm-tools/...
# Registrado no PVE::API2::Nodes::Nodeinfo pelo patch de 1 linha (ver
# MMPve::Core::Patch). Este é o ÚNICO lugar autorizado a usar módulos
# internos do PVE (regra do plano/AGENTS.md).
#
# Rotas (núcleo):
#   GET  mm-tools                  índice (versão, módulos, revisão)
#   GET  mm-tools/config           estado desejado + digest
#   PUT  mm-tools/config           salva (digest obrigatório p/ CAS)
#   POST mm-tools/apply            aplica neste node (worker → Task Log)
#   GET  mm-tools/status           diagnóstico deste node
# Módulos (subclass): mm-tools/renumber, mm-tools/restore, mm-tools/branding,
# mm-tools/ui, mm-tools/updates, mm-tools/poollimits

use strict;
use warnings;

use JSON::PP qw(decode_json);
use PVE::JSONSchema qw(get_standard_option);
use PVE::RESTHandler;
use PVE::RPCEnvironment;
use PVE::SafeSyslog;

use MMPve::Core::Config;
use MMPve::Core::Apply;
use MMPve::Core::Status;
use MMPve::Core::Patch;
use MMPve::Core::Runner;
use MMPve::Core::Util qw(random_uuid);

use base qw(PVE::RESTHandler);



sub mm_version {
    return $MMPve::Core::Config::VERSION;
}

__PACKAGE__->register_method({
    name => 'index',
    path => '',
    method => 'GET',
    proxyto => 'node',
    permissions => { check => ['perm', '/', ['Sys.Audit']] },
    description => 'mm-pve-tools index (MasterMind).',
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
        },
    },
    returns => {
        type => 'object',
        properties => {
            version => { type => 'string' },
            revision => { type => 'integer' },
            modules => { type => 'object' },
        },
    },
    code => sub {
        my ($param) = @_;

        my ($cfg, $digest, $absent) = MMPve::Core::Config->load;
        return {
            version => mm_version(),
            revision => $cfg->{revision},
            modules => $cfg->{modules},
            absent => $absent ? 1 : 0,
            digest => $digest,
        };
    },
});

__PACKAGE__->register_method({
    name => 'get_config',
    path => 'config',
    method => 'GET',
    proxyto => 'node',
    permissions => { check => ['perm', '/', ['Sys.Audit']] },
    description => 'Read the desired MasterMind module state (/etc/pve/mm-tools/config.json).',
    protected => 1,
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
        },
    },
    returns => {
        type => 'object',
        properties => {
            config => { type => 'object' },
            digest => { type => 'string' },
        },
    },
    code => sub {
        my ($param) = @_;

        my ($cfg, $digest, $absent) = MMPve::Core::Config->load;
        return { config => $cfg, digest => $digest // '', absent => $absent ? 1 : 0 };
    },
});

__PACKAGE__->register_method({
    name => 'set_config_section',
    path => 'config/{section}',
    method => 'PUT',
    proxyto => 'node',
    permissions => { check => ['perm', '/', ['Sys.Modify']] },
    description => 'Save one desired-state section; the CAS digest is optional on the first write.',
    protected => 1,
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            section => {
                type => 'string',
                pattern => '^(modules|vmid_scheme|restore|branding|ui|updates|poollimits)$',
            },
            digest => {
                type => 'string',
                optional => 1,
                description => 'sha256 of the current file, read by GET (CAS).',
                pattern => '^sha256:[0-9a-f]{64}$',
            },
            value => {
                type => 'string',
                description => 'JSON serialized for the changed section only.',
                maxLength => 1024 * 1024,
            },
        },
    },
    returns => { type => 'object' },
    code => sub {
        my ($param) = @_;
        my $value = eval { decode_json($param->{value}) };
        die "value must contain valid JSON: $@\n" if $@;
        my ($saved, $digest) = MMPve::Core::Config->save_section(
            $param->{section}, $value, digest => $param->{digest});
        return {
            revision => $saved->{revision},
            digest => $digest,
            section => $param->{section},
            value => $saved->{ $param->{section} },
        };
    },
});

__PACKAGE__->register_method({
    name => 'apply',
    path => 'apply',
    method => 'POST',
    proxyto => 'node',
    permissions => { check => ['perm', '/', ['Sys.Modify']] },
    description => 'Apply patches and modules on this node (worker task; follow the Task Log).',
    protected => 1,
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
            patches => {
                type => 'boolean',
                description => 'Also apply pve-manager patches (default: yes).',
                optional => 1,
                default => 1,
            },
        },
    },
    returns => { type => 'string' },
    code => sub {
        my ($param) = @_;
        my $rpcenv = PVE::RPCEnvironment->get();
        my $authuser = $rpcenv->get_user();
        my $node = $param->{node};
        my $realcmd = sub {
            my ($upid) = @_;
            my @cmd = ('/usr/sbin/mm-pve', '--json', 'apply', '--no-reload');
            push @cmd, '--no-patches' if exists($param->{patches}) && !$param->{patches};
            my $res = MMPve::Core::Runner->run(\@cmd, timeout => 240);
            die "mm-pve apply failed (rc=$res->{rc}): "
                . ($res->{err} || $res->{error} || 'no diagnostic') . "\n"
                unless $res->{ok};
            my $data = eval { decode_json($res->{out}) };
            die "mm-pve apply did not return valid JSON: $@\n" if $@ || ref($data) ne 'HASH';
            die "mm-pve apply reported failure (rc=0): "
                . ($data->{error} || 'result ok=false') . "\n"
                unless $data->{ok};

            if ($data->{skipped}) {
                print "apply skipped: $data->{reason}; the timer will retry\n";
            } elsif ($data->{reload_required}) {
                my $unit = 'mm-pve-reload-' . substr(random_uuid(), 0, 12);
                my $reload = MMPve::Core::Runner->run([
                    'systemd-run', '--no-block', '--collect', "--unit=$unit",
                    '/usr/sbin/mm-pve', '--json', 'patch', 'reload-verify',
                    '--fallback-daemons', 'pveproxy,pvedaemon',
                ], timeout => 30);
                die "could not schedule post-apply reload (unit $unit): "
                    . ($reload->{err} || $reload->{error} || "rc=$reload->{rc}") . "\n"
                    unless $reload->{ok};
                print "apply completed; reload scheduled in unit $unit\n";
            } else {
                print "apply completed; reload not required\n";
            }
        };
        return $rpcenv->fork_worker('mmapply', "apply-$node", $authuser, $realcmd);
    },
});

__PACKAGE__->register_method({
    name => 'status',
    path => 'status',
    method => 'GET',
    proxyto => 'node',
    permissions => { check => ['perm', '/', ['Sys.Audit']] },
    description => 'Node diagnostics: versions, patches, honest apply state, ntfs3g.',
    protected => 1,
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
        },
    },
    returns => { type => 'object' },
    code => sub {
        my ($param) = @_;

        my $rpcenv = PVE::RPCEnvironment->get();
        my $authuser = $rpcenv->get_user();
        my ($cfg) = MMPve::Core::Config->load;
        my $status = MMPve::Core::Status->collect(skip_ntfs3g => 0, config => $cfg,
            authuser => $authuser);
        $status->{status} = $status->{applied}{state}
            if ref($status->{applied}) eq 'HASH';
        $status->{failures} = $status->{applied}{failures}
            if ref($status->{applied}) eq 'HASH';
        return $status;
    },
});

# ---------------------------------------------------------------- módulos

use PVE::API2::MMTools::Renumber;
__PACKAGE__->register_method({
    subclass => "PVE::API2::MMTools::Renumber",
    path => 'renumber',
});

use PVE::API2::MMTools::Restore;
__PACKAGE__->register_method({
    subclass => "PVE::API2::MMTools::Restore",
    path => 'restore',
});

use PVE::API2::MMTools::Branding;
__PACKAGE__->register_method({
    subclass => "PVE::API2::MMTools::Branding",
    path => 'branding',
});

use PVE::API2::MMTools::Ui;
__PACKAGE__->register_method({
    subclass => "PVE::API2::MMTools::Ui",
    path => 'ui',
});

use PVE::API2::MMTools::Updates;
__PACKAGE__->register_method({
    subclass => "PVE::API2::MMTools::Updates",
    path => 'updates',
});

use PVE::API2::MMTools::Poollimits;
__PACKAGE__->register_method({
    subclass => "PVE::API2::MMTools::Poollimits",
    path => 'poollimits',
});

1;
