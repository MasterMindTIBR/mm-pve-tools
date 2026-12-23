#!/usr/bin/perl
# O timer disparou no meio de um dist-upgrade e o apply reiniciou os daemons do
# HA junto com o dpkg. A guarda existia, mas testava com flock(), que não
# enxerga a trava fcntl() do apt/dpkg. Aqui um outro processo toma a trava do
# mesmo jeito que o dpkg.
use strict;
use warnings;
use Test::More;
use FindBin qw($Bin);
use Fcntl qw(:DEFAULT :flock :seek);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP qw(decode_json);

use lib "$Bin/../../lib", "$Bin/../../perl", "$Bin/../lib";
use MMPve::Core::Apply;
use MMPve::Core::Patch;
use MMPve::Core::Util qw(read_file write_file_atomic);
use MMPve::Module::Updates;
require "$Bin/../lib/TestPatchFixture.pm";

my $repo = "$Bin/../..";
my $tmp = tempdir('mm-pve-dpkg-XXXXXX', TMPDIR => 1, CLEANUP => 1);
$ENV{MM_PVE_ROOT} = $tmp;
$ENV{MM_PVE_CONFIG_DIR} = "$tmp/etc/pve/mm-tools";
make_path("$tmp/var/lib/dpkg");
my $frontend = "$tmp/var/lib/dpkg/lock-frontend";
my $database = "$tmp/var/lib/dpkg/lock";
write_file_atomic($_, '', 0640) for $frontend, $database;

sub try_fcntl {
    my ($path) = @_;
    open(my $fh, '+<', $path) or die "$path: $!";
    my $lock = pack('s s x4 q q i x4', F_WRLCK, SEEK_SET, 0, 0, 0);
    return fcntl($fh, F_SETLK, $lock) ? $fh : undef;
}

# Roda $code enquanto outro processo segura a trava, como o dpkg.
sub with_dpkg_running {
    my ($path, $code) = @_;
    pipe(my $ready_r, my $ready_w) or die $!;
    pipe(my $stop_r, my $stop_w) or die $!;
    my $pid = fork() // die $!;
    if (!$pid) {
        close($ready_r); close($stop_w);
        my $fh = try_fcntl($path);
        syswrite($ready_w, $fh ? '1' : '0');
        sysread($stop_r, my $eof, 1);
        require POSIX; POSIX::_exit(0);
    }
    close($ready_w); close($stop_r);
    sysread($ready_r, my $locked, 1);
    is($locked, '1', 'trava tomada por outro processo') or diag $path;
    my $ok = eval { $code->($pid); 1 };
    my $error = $@;
    close($stop_w);
    waitpid($pid, 0);
    die $error unless $ok;
}

# Outro processo consegue a trava agora? (a própria nunca se vê ocupada)
sub free_for_others {
    my $pid = fork() // die $!;
    if (!$pid) { require POSIX; POSIX::_exit(try_fcntl($frontend) ? 0 : 1) }
    waitpid($pid, 0);
    return $? == 0;
}

sub mm {
    my @args = @_;
    my $out = `perl -I$repo/lib -I$repo/perl $repo/bin/mm-pve @args 2>&1`;
    return ($? >> 8, $out);
}

for my $path ($frontend, $database) {
    (my $name = $path) =~ s{.*/}{};
    subtest "apply sai com sucesso sem fazer nada com $name tomado" => sub {
        my $patched = 0;
        no warnings 'redefine';
        local *MMPve::Core::Patch::apply = sub { $patched++; return { ok => 1, changed => 0 } };
        local *MMPve::Core::Patch::reload_services = sub { return { ok => 1 } };
        with_dpkg_running($path, sub {
            my ($pid) = @_;
            my $r = MMPve::Core::Apply->apply_all;
            ok($r->{ok}, 'sucesso');
            ok($r->{skipped}, 'pulado');
            like($r->{reason} // '', qr/apt\/dpkg is running \(pid $pid\)/, 'motivo diz quem segura');
            is($patched, 0, 'nenhum patch nem reload');
            ok(!-e MMPve::Core::Apply->state_path, 'resultado anterior não é sobrescrito');
            ok(MMPve::Module::Updates->dpkg_locked, 'dpkg_locked enxerga a trava');
        });
        ok(!MMPve::Module::Updates->dpkg_locked, 'trava livre depois');
    };
}

subtest 'CLI do timer: rc 0 e tenta no ciclo seguinte' => sub {
    with_dpkg_running($frontend, sub {
        my ($rc, $out) = mm('apply', '--no-patches');
        is($rc, 0, 'unit não falha') or diag $out;
        like($out, qr/apply skipped: apt\/dpkg is running/, 'diz que pulou');
        ok(!-e MMPve::Core::Apply->state_path, 'nada aplicado');
    });
    my ($rc, $out) = mm('apply', '--no-patches');
    is($rc, 0, 'ciclo seguinte') or diag $out;
    ok(-e MMPve::Core::Apply->state_path, 'aplicado');
    unlink MMPve::Core::Apply->state_path;
};

subtest 'postinst aplica com a trava do dpkg tomada' => sub {
    with_dpkg_running($frontend, sub {
        my ($rc, $out) = mm('apply', '--from-postinst', '--no-patches');
        is($rc, 0, 'rc 0') or diag $out;
        unlike($out, qr/skipped/, 'não pula');
        ok(-e MMPve::Core::Apply->state_path, 'aplicado');
    });
    like(read_file("$repo/debian/mm-pve-tools.postinst"),
        qr/^\s*mm-pve apply --from-postinst \|\| true$/m, 'postinst usa a opção');
};

subtest 'apt/dpkg não começa no meio do apply' => sub {
    my ($during, $busy);
    no warnings 'redefine';
    local *MMPve::Core::Patch::apply = sub {
        $busy = MMPve::Module::Updates->dpkg_locked;    # não pode soltar a trava
        $during = free_for_others();
        return { ok => 1, changed => 0 };
    };
    local *MMPve::Core::Patch::reload_services = sub { return { ok => 1 } };
    ok(MMPve::Core::Apply->apply_all->{ok}, 'apply');
    ok(!$during, 'trava do dpkg segura durante o apply');
    ok(!$busy, 'a própria trava não conta como dpkg em andamento');
    ok(free_for_others(), 'solta no fim');

    local *MMPve::Core::Patch::apply = sub { die "falha simulada\n" };
    ok(!eval { MMPve::Core::Apply->apply_all; 1 }, 'apply morreu');
    ok(free_for_others(), 'solta também quando o apply morre');
};

subtest 'um apply por vez' => sub {
    open(my $other, '>>', "$tmp/var/lib/mm-pve-tools/apply.lock") or die $!;
    flock($other, LOCK_EX) or die $!;
    local $MMPve::Core::NodeLock::APPLY_WAIT = 0;
    my $r = MMPve::Core::Apply->apply_all(patches => 0);
    ok($r->{ok} && $r->{skipped}, 'segundo apply pula');
    like($r->{reason}, qr/another mm-pve apply/, 'motivo');
    ok(free_for_others(), 'sem tocar na trava do dpkg');
};

subtest 'reload agendado pela GUI espera o dpkg e roda no próximo apply' => sub {
    with_dpkg_running($frontend, sub {
        my ($rc, $out) = mm('--json', 'patch', 'reload-verify', '--fallback-daemons', 'pveproxy,pvedaemon');
        is($rc, 0, 'rc 0') or diag $out;
        ok(decode_json($out)->{skipped}, 'adiado');
    });
    ok(MMPve::Core::Patch->reload_pending, 'continua pendente');
    my @reloads;
    no warnings 'redefine';
    local *MMPve::Core::Patch::_restart_and_verify = sub { push @reloads, $_[1]; return { ok => 1 } };
    my $r = MMPve::Core::Apply->apply_all;
    is_deeply($reloads[0], [qw(pveproxy pvedaemon)], 'timer fez o reload adiado');
    ok($r->{deferred_reload}{ok}, 'registrado no resultado');
    ok(!MMPve::Core::Patch->reload_pending, 'pendência resolvida');
};

subtest 'falha de reload tenta de novo sozinha, com espera crescente' => sub {
    MMPve::Core::Patch->register_module('MMPve::Module::TestPatchFixture');
    my $root = "$tmp/retry";
    local $ENV{MM_PVE_ROOT} = $root;
    my %body = (
        'MMTestGuestHelpers.pm' => "package PVE::GuestHelpers;\nsub exec_hookscript {\n    return;\n}\n1;\n",
        'MMTestAccessControl.pm' => "package PVE::AccessControl;\nsub add_vm_to_pool {\n    return;\n}\n1;\n",
        'MMTestAbstractConfig.pm' => "package PVE::AbstractConfig;\nsub write_config {\n    return;\n}\n1;\n",
        'MMTestStorage.pm' => "package PVE::Storage;\nsub vdisk_alloc {\n    return;\n}\n1;\n",
        'API2/MMTestPool.pm' => "package PVE::API2::Pool;\nsub register_method {\n    return;\n}\n1;\n",
    );
    make_path("$root/usr/share/perl5/PVE/API2");
    write_file_atomic("$root/usr/share/perl5/PVE/$_", $body{$_}) for keys %body;

    my ($healthy, $reloads) = (0, 0);
    no warnings 'redefine';
    local *MMPve::Core::Patch::_restart_and_verify = sub { $reloads++; return { ok => $healthy } };
    my $apply = sub {
        my $r = MMPve::Core::Patch->apply(core => 0, active_modules => { testpatchfixture => 1 },
            syntax_check => 'never');
        return $r->{modules}{'MMPve::Module::TestPatchFixture'};
    };
    my $expire = sub {
        my $state = MMPve::Core::Patch::_patch_state();
        $_->{failure}{retry_after} = time() - 1 for grep { ref eq 'HASH' && $_->{failure} } values %{$state};
        MMPve::Core::Patch->_save_patch_state($state);
    };

    my $first = $apply->();
    ok(!$first->{ok}, 'reload falhou');
    ok($first->{reverted}, 'patch revertido');
    like($first->{error}, qr/attempt 1, automatic retry after/, 'erro diz quando tenta de novo');
    my $wait = $first->{failure}{retry_after} - time();
    ok($wait > 0 && $wait < 270, 'primeira nova tentativa cabe no próximo ciclo') or diag $wait;

    my $before = $reloads;
    ok(!$apply->()->{ok}, 'antes da hora continua em erro');
    is($reloads, $before, 'sem reiniciar daemon');
    is(MMPve::Core::Patch->check(core => 0)->{guest_helpers}{status}, 'previous_failure',
        'status honesto enquanto espera');

    $expire->();
    my $second = $apply->();
    is($second->{failure}{reload_attempts}, 2, 'segunda tentativa contada');
    cmp_ok($second->{failure}{retry_after} - time(), '>', 300, 'espera cresce além de um ciclo');

    $expire->();
    $healthy = 1;
    ok($apply->()->{ok}, 'recupera sem clear-failures');
    is(MMPve::Core::Patch->check(core => 0)->{guest_helpers}{status}, 'applied', 'patch aplicado');

    MMPve::Core::Patch->_record_reload_failure(['guest_helpers'],
        MMPve::Core::Patch->targets, 'guest_helpers', 40);
    my $capped = MMPve::Core::Patch::_patch_state()->{guest_helpers}{failure}{retry_after} - time();
    cmp_ok($capped, '<=', $MMPve::Core::Patch::RELOAD_RETRY_MAX, 'espera tem teto');
};

done_testing();
