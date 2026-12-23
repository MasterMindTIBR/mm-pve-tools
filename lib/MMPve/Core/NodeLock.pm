package MMPve::Core::NodeLock;

# Exclusão mútua do apply neste node, em duas travas:
#
#  1. /var/lib/mm-pve-tools/apply.lock (flock): um apply/reload por vez.
#  2. /var/lib/dpkg/lock-frontend (fcntl): a trava que apt e dpkg usam. Quem
#     aplica SEGURA essa trava até terminar; só consultar deixaria uma janela
#     entre a consulta e o início do dpkg.
#
# apt e dpkg travam com fcntl(F_SETLK). No Linux, flock(2) e fcntl(2) não se
# enxergam: testar com flock() sempre responde "livre", mesmo no meio de um
# dist-upgrade.
#
# Travas fcntl pertencem ao processo e caem quando ele fecha QUALQUER
# descritor do arquivo. Por isso, enquanto a trava é nossa, dpkg_busy não abre
# os arquivos de novo.

use strict;
use warnings;
use Fcntl qw(:DEFAULT :flock :seek);
use Time::HiRes ();
use MMPve::Core::Util qw(root_path ensure_dir);

our $VERSION = '@MM_PVE_VERSION@';

# Espera máxima por outro apply do mm-pve. Por apt/dpkg não se espera.
our $APPLY_WAIT = 60;

my $FRONTEND = '/var/lib/dpkg/lock-frontend';
my $DATABASE = '/var/lib/dpkg/lock';

# struct flock do Linux de 64 bits: type, whence, (pad), start, len, pid, (pad)
my $FLOCK = 's s x4 q q i x4';

my $holding = 0;

sub _open_lock {
    my ($name) = @_;
    my $path = root_path($name);
    my $fh;
    return $fh if open($fh, '+<', $path);
    return $fh if open($fh, '<', $path);
    return;
}

# PID de quem impede a nossa trava, ou 0.
sub _holder {
    my ($fh) = @_;
    my $lock = pack($FLOCK, F_WRLCK, SEEK_SET, 0, 0, 0);
    return 0 unless fcntl($fh, F_GETLK, $lock);
    my ($type, undef, undef, undef, $pid) = unpack($FLOCK, $lock);
    return 0 if $type == F_UNLCK;
    return $pid || -1;
}

# Verdadeiro se outro processo (apt, dpkg, unattended-upgrades) usa o dpkg.
sub dpkg_busy {
    my ($class) = @_;
    return 0 if $holding;
    for my $name ($FRONTEND, $DATABASE) {
        my $fh = _open_lock($name) or next;
        my $pid = _holder($fh);
        close($fh);
        return $pid if $pid;
    }
    return 0;
}

# Devolve (trava) ou (undef, motivo). A trava vale até o objeto sair de escopo.
# opts: under_dpkg => 1 quando o chamador é o postinst do próprio pacote: o
# dpkg que o executa já segura a trava, e nenhum outro dpkg pode começar.
sub acquire {
    my ($class, %opts) = @_;
    my $dir = root_path('/var/lib/mm-pve-tools');
    ensure_dir($dir);
    open(my $own, '>>', "$dir/apply.lock") or die "could not open $dir/apply.lock: $!\n";
    my $deadline = Time::HiRes::time() + $APPLY_WAIT;
    until (flock($own, LOCK_EX | LOCK_NB)) {
        return (undef, 'another mm-pve apply is running') if Time::HiRes::time() >= $deadline;
        Time::HiRes::sleep(0.2);
    }
    my $self = bless { own => $own }, $class;
    return $self if $opts{under_dpkg};

    if (my $pid = $class->dpkg_busy) {
        return (undef, _busy_reason($pid));
    }
    # Sem dpkg (testes, --root) não há arquivo e nada a travar.
    my $fh = _open_lock($FRONTEND) or return $self;
    my $lock = pack($FLOCK, F_WRLCK, SEEK_SET, 0, 0, 0);
    if (!fcntl($fh, F_SETLK, $lock)) {
        # O dpkg começou depois da consulta acima.
        my ($busy, $error) = ($!{EAGAIN} || $!{EACCES}, "$!");
        return (undef, _busy_reason(_holder($fh))) if $busy;
        die "could not lock $FRONTEND: $error\n";
    }
    $self->{dpkg} = $fh;
    $holding = 1;
    return $self;
}

sub _busy_reason {
    my ($pid) = @_;
    return 'apt/dpkg is running' . ($pid > 0 ? " (pid $pid)" : '');
}

sub DESTROY {
    my ($self) = @_;
    if (my $fh = delete $self->{dpkg}) {
        close($fh);
        $holding = 0;
    }
    close($self->{own}) if $self->{own};
    return;
}

1;
