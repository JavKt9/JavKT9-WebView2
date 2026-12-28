package GCJavUpdateUI;

use strict;
use warnings;
use utf8;
use File::Spec;
use Cwd qw(abs_path);
use File::Temp ();
use JSON::PP ();
use POSIX qw(WNOHANG);
use Scalar::Util qw(weaken);

# This UI is experimental only. A copied AppxManifest.xml is not proof
# of a registered package: our test directory was restored from MSIX files.
# WindowsApps always wins, including paths resolved through an alias.
# For other roots, the explicit local test marker allows reference-only
# discovery. Without it, an MSIX manifest is treated conservatively.
sub identity {
    my ($root) = @_;
    return {channel=>'unknown'} unless defined($root) && !ref($root)
        && File::Spec->file_name_is_absolute($root) && -d $root;
    return {channel=>'store'} if $root =~ m{(?:^|[\\/])WindowsApps(?:[\\/]|$)}i;
    my $resolved = eval { abs_path($root) };
    return {channel=>'unknown'} unless defined($resolved) && -d $resolved;
    return {channel=>'store'} if $resolved =~ m{(?:^|[\\/])WindowsApps(?:[\\/]|$)}i;

    my $fallback = {channel=>-f File::Spec->catfile($resolved,'AppxManifest.xml')
        ? 'store' : 'unknown'};
    my $marker = File::Spec->catfile($resolved,'JavKT9-TestProfile.txt');
    return $fallback unless -f $marker;
    open my $fh,'<:raw',$marker or return $fallback;
    my $name = '';
    my $n = read($fh,$name,128);
    close $fh;
    return $fallback unless defined($n) && $n < 128;
    $name =~ s/\s+\z//;
    return $fallback unless $name eq 'JavKT9-Experimental1000';
    return {channel=>'experimental',current_version=>'0.9.9.1-rc.1'};
}

sub _launch {
    my ($worker) = @_;
    die "Unsupported process platform\n" unless $^O eq 'MSWin32';
    # Only the installed Perl executable and our installed script are
    # arguments. No shell command, collection data or remote arguments.
    return system(1, File::Spec->rel2abs($^X), $worker);
}

sub _start_job {
    my ($root) = @_;
    die "Unsupported update channel\n" unless identity($root)->{channel} eq 'experimental';
    my $worker = File::Spec->catfile($root,'app','bin','javkt9-update-check.pl');
    die "Missing update worker\n" unless -f $worker;
    my $dir = File::Temp->newdir('javkt9-update-XXXXXXXX', TMPDIR=>1, CLEANUP=>1);
    my $out = File::Spec->catfile("$dir",'result.json');
    local $ENV{JAVKT9_UPDATE_RESULT} = $out;
    local $ENV{PERL5OPT}; # The release worker needs no ambient startup options.
    my $pid = _launch($worker);
    die "Cannot start update worker\n" unless defined($pid) && $pid > 0;
    return {pid=>$pid,dir=>$dir,out=>$out};
}

sub _read_result {
    my ($out) = @_;
    my $bad = {status=>'worker_error'};
    return $bad unless -f $out && -s $out && -s $out <= 4096;
    open my $fh,'<:raw',$out or return $bad;
    my $raw = '';
    my $n = read($fh,$raw,4097);
    close $fh;
    return $bad unless defined($n) && $n > 0 && $n <= 4096;
    my $r = eval { JSON::PP->new->utf8->decode($raw) };
    return $bad unless ref($r) eq 'HASH'
        && ($r->{channel}//'') eq 'experimental'
        && ($r->{current_version}//'') eq '0.9.9.1-rc.1'
        && !ref($r->{reference_only}) && ($r->{reference_only}//'') eq '1';
    my $s = $r->{status};
    return $bad unless defined($s) && !ref($s)
        && $s =~ /\A(?:reference_newer|same_version|local_newer|stable_unavailable|http_error|network_error|invalid_response|not_stable)\z/;
    my %safe = (status=>$s);
    if ($s =~ /\A(?:reference_newer|same_version|local_newer)\z/) {
        my $v = $r->{latest_version};
        return $bad unless defined($v) && !ref($v)
            && $v =~ /\A(?:0|[1-9][0-9]{0,5})(?:\.(?:0|[1-9][0-9]{0,5})){2,3}\z/;
        $safe{latest_version} = $v;
    }
    return \%safe; # Do not expose URLs or other worker content to the UI.
}

sub _poll_job {
    my ($job) = @_;
    return $job->{done} if $job->{done};
    my $wait = waitpid($job->{pid},WNOHANG);
    return undef if $wait == 0;
    my $status = $?;
    my $result = $job->{cancelled} ? {status=>'cancelled'}
        : $wait == $job->{pid} && $status == 0 ? _read_result($job->{out})
        : {status=>'worker_error'};
    $job->{done} = $result;
    delete $job->{dir}; # File::Temp removes the private directory after reaping.
    return $result;
}

sub _cancel_job {
    my ($job) = @_;
    return unless $job && !$job->{done} && !$job->{cancelled};
    $job->{cancelled} = 1;
    return if _poll_job($job);
    # The only target is the still-running child created by _start_job.
    kill 9,$job->{pid};
}

sub _message {
    my ($result,$es) = @_;
    my $s=$result->{status};
    my $v=$result->{latest_version}//'';
    my %es = (
        checking=>'Consultando versiones oficiales de JavKT9...',
        stable_unavailable=>'No hay una versión estable disponible o no se pudo acceder a ella. Esto no confirma que JavKT9 esté actualizado.',
        reference_newer=>"Versión estable publicada: $v. Esta instalación experimental solo muestra la información; no se instalará nada.",
        same_version=>"Versión estable publicada: $v. No se instalará nada en esta edición experimental.",
        local_newer=>"Versión estable publicada: $v. La versión base local es posterior; no se instalará nada.",
        store_managed=>'Esta instalación empaquetada debe utilizar su propio canal de distribución. No se consultará GitHub.',
        unsupported=>'No se pudo identificar un canal de actualización autorizado. No se consultará GitHub.',
        timeout=>'La consulta tardó demasiado. No se modificó la instalación.',
        cancelled=>'Consulta cancelada.',
    );
    my %en = (
        checking=>'Checking official JavKT9 releases...',
        stable_unavailable=>'No stable release is available or it could not be accessed. This does not confirm that JavKT9 is up to date.',
        reference_newer=>"Published stable version: $v. This experimental installation displays it for reference only; nothing will be installed.",
        same_version=>"Published stable version: $v. Nothing will be installed in this experimental edition.",
        local_newer=>"Published stable version: $v. The local base version is newer; nothing will be installed.",
        store_managed=>'This packaged installation must use its own distribution channel. GitHub will not be queried.',
        unsupported=>'No authorized update channel could be identified. GitHub will not be queried.',
        timeout=>'The check took too long. The installation was not modified.',
        cancelled=>'Check cancelled.',
    );
    return $es ? ($es{$s}//'No se pudo comprobar la versión oficial. No se modificó la instalación.')
        : ($en{$s}//'Could not check the official release. The installation was not modified.');
}

sub show {
    my ($class,$parent,$es) = @_;
    if (my $previous=$parent->{gcjavUpdateState}) {
        $previous->{dialog}->present if $previous->{dialog};
        return; # No duplicate worker, including while a cancelled one exits.
    }
    my $root = $ENV{GCJAV_ROOT};
    my $id = identity($root);
    my $dialog = Gtk3::MessageDialog->new(
        $parent,['destroy-with-parent'],'info','none','JavKT9 Update Manager');
    $dialog->add_button($es ? 'Cerrar' : 'Close','close');
    $dialog->set_title($es ? 'Buscar actualizaciones' : 'Check for updates');
    $dialog->set_modal(0);
    my $state = {dialog=>$dialog};
    $parent->{gcjavUpdateState} = $state;
    my $owner = $parent;
    weaken($owner);
    my $clear = sub {
        delete $owner->{gcjavUpdateState} if $owner && !$state->{dialog} && !$state->{job};
    };
    my $display = sub {
        my ($r)=@_;
        $state->{dialog}->set_property('secondary-text',_message($r,$es))
            if $state->{dialog};
    };
    $dialog->signal_connect(response=>sub { $_[0]->destroy });
    $dialog->signal_connect(destroy=>sub {
        delete $state->{dialog};
        _cancel_job($state->{job}) if $state->{job};
        $clear->();
    });
    if ($id->{channel} ne 'experimental') {
        $display->({status=>$id->{channel} eq 'store' ? 'store_managed' : 'unsupported'});
        $dialog->show_all;
        return;
    }
    $display->({status=>'checking'});
    $dialog->show_all;
    my $job = eval { _start_job($root) };
    if (!$job) {
        $display->({status=>'worker_error'});
        return;
    }
    $state->{job} = $job;
    my $ticks=0;
    Glib::Timeout->add(100,sub {
        my $r = _poll_job($job);
        if ($r) {
            delete $state->{job};
            $display->($r) unless $state->{timed_out};
            $clear->();
            return 0;
        }
        if (++$ticks >= 300 && !$state->{timed_out}) {
            $state->{timed_out}=1;
            _cancel_job($job);
            $display->({status=>'timeout'});
        }
        return 1;
    });
}

1;
