use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../app/lib/gcstar";
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use File::Copy qw(copy);
use File::Spec;
use Time::HiRes qw(sleep time);
use JSON::PP ();
use GCJavUpdateUI;

# Actual worker + separate process, with an entirely synthetic release module.
# GTK widgets/timers below are fixtures, not a live desktop.
my $root=tempdir(CLEANUP=>1);
my $lib=File::Spec->catdir($root,'app','lib','gcstar');
my $bin=File::Spec->catdir($root,'app','bin');
make_path($lib,$bin);
my $marker=File::Spec->catfile($root,'JavKT9-TestProfile.txt');
my $manifest=File::Spec->catfile($root,'AppxManifest.xml');
sub write_raw {
    my ($path,$raw)=@_;
    open my $fh,'>:raw',$path or die $!;
    print {$fh} $raw or die $!;
    close $fh or die $!;
}
write_raw($marker,"JavKT9-Experimental1000\r\n");
copy("$FindBin::Bin/../app/lib/gcstar/GCJavUpdateUI.pm",File::Spec->catfile($lib,'GCJavUpdateUI.pm')) or die $!;
copy("$FindBin::Bin/../app/bin/javkt9-update-check.pl",File::Spec->catfile($bin,'javkt9-update-check.pl')) or die $!;
write_raw(File::Spec->catfile($lib,'GCJavUpdateManager.pm'), <<'FAKE');
package GCJavUpdateManager;
sub check {
    my ($class,%args)=@_;
    select(undef,undef,undef,0.4);
    return {%args,reference_only=>1,status=>'reference_newer',latest_version=>'1.2.3',release_url=>'https://untrusted.invalid/'};
}
1;
FAKE

# Native Windows system(1, ...) is tested on Windows. Unix uses an actual
# fork/exec only in this fixture, so the worker protocol is exercised locally.
if ($^O ne 'MSWin32') {
    no warnings 'redefine';
    *GCJavUpdateUI::_launch = sub {
        my ($worker)=@_;
        my $pid=fork();
        die $! unless defined $pid;
        if (!$pid) { exec {$^X} $^X,$worker; die $! }
        return $pid;
    };
}
sub finish_job {
    my ($job)=@_;
    my $until=time()+10;
    while (time()<$until) {
        my $r=GCJavUpdateUI::_poll_job($job);
        return $r if $r;
        sleep(0.03);
    }
    GCJavUpdateUI::_cancel_job($job);
    die "Worker fixture timed out";
}

subtest 'identify copied manifest correctly; WindowsApps always takes precedence' => sub {
    is(GCJavUpdateUI::identity($root)->{channel},'experimental','marker recognized');
    is(GCJavUpdateUI::identity($root)->{current_version},'0.9.9.1-rc.1','base app version, not MSIX revision');
    write_raw($manifest,'fixture');
    is(GCJavUpdateUI::identity($root)->{channel},'experimental','copied manifest does not mask explicit test marker');
    unlink $marker or die $!;
    is(GCJavUpdateUI::identity($root)->{channel},'store','manifest without marker stays packaged');
    ok(!eval { GCJavUpdateUI::_start_job($root); 1 },'unmarked packaged copy cannot launch worker');
    write_raw($marker,'JavKT9');
    is(GCJavUpdateUI::identity($root)->{channel},'store','wrong marker cannot override manifest');
    unlink $manifest or die $!;
    is(GCJavUpdateUI::identity($root)->{channel},'unknown','unrecognized identity refused');
    ok(!eval { GCJavUpdateUI::_start_job($root); 1 },'unknown copy cannot launch worker');
    write_raw($marker,"JavKT9-Experimental1000\r\n");

    my $installed=File::Spec->catdir($root,'WindowsApps','fixture');
    make_path($installed);
    write_raw(File::Spec->catfile($installed,'JavKT9-TestProfile.txt'),"JavKT9-Experimental1000\n");
    write_raw(File::Spec->catfile($installed,'AppxManifest.xml'),'fixture');
    is(GCJavUpdateUI::identity($installed)->{channel},'store','WindowsApps wins even with correct marker');
    ok(!eval { GCJavUpdateUI::_start_job($installed); 1 },'WindowsApps cannot launch worker');
    SKIP: {
        skip 'symbolic link fixture unavailable on Windows',1 if $^O eq 'MSWin32';
        my $alias=File::Spec->catdir($root,'alias');
        skip 'symbolic link unavailable',1 unless symlink($installed,$alias);
        is(GCJavUpdateUI::identity($alias)->{channel},'store','resolved WindowsApps cannot be hidden by alias');
    }
};
subtest 'real child process is asynchronous, returns only validated fields, cleans up' => sub {
    write_raw($manifest,'copied manifest');
    my $before=time();
    my $job=GCJavUpdateUI::_start_job($root);
    ok($job->{pid}>0,'worker launched');
    ok(time()-$before<3,'start is bounded for a local fixture');
    ok(!defined(GCJavUpdateUI::_poll_job($job)),'child remains pending during its simulated request');
    my $out=$job->{out};
    my $result=finish_job($job);
    is($result->{status},'reference_newer','reference returned');
    is($result->{latest_version},'1.2.3','validated release version');
    ok(!exists($result->{release_url}),'untrusted link discarded');
    ok(!-e $out,'temporary output removed after child exit');
    is_deeply(GCJavUpdateUI::_poll_job($job),$result,'completed status is stable');
    unlink $manifest or die $!;
};
subtest 'cancelling a child does not return a release' => sub {
    my $job=GCJavUpdateUI::_start_job($root);
    GCJavUpdateUI::_cancel_job($job);
    my $r=finish_job($job);
    is($r->{status},'cancelled','cancelled child cannot return release');
    ok(!-e $job->{out},'temporary data removed after cancellation');
};
subtest 'worker data rejected when wrong channel, schema, status or version' => sub {
    my $out=File::Spec->catfile($root,'invalid.json');
    my %valid=(channel=>'experimental',current_version=>'0.9.9.1-rc.1',reference_only=>1,
        status=>'reference_newer',latest_version=>'1.2.3');
    for my $override ({channel=>'github'},{reference_only=>0},{status=>'newer_release'},
        {latest_version=>'1.2.3/<script>'},{current_version=>'1.0.999.0'}) {
        write_raw($out,JSON::PP->new->encode({%valid,%$override}));
        is(GCJavUpdateUI::_read_result($out)->{status},'worker_error','invalid metadata refused');
    }
    write_raw($out,'x' x 4097);
    is(GCJavUpdateUI::_read_result($out)->{status},'worker_error','oversized output refused');
    write_raw($out,JSON::PP->new->encode({%valid,status=>'stable_unavailable'}));
    is(GCJavUpdateUI::_read_result($out)->{status},'stable_unavailable','404 condition retained');
};

{
    package Gtk3::MessageDialog;
    our @created;
    sub new {
        my $self=bless {signals=>{},properties=>{},presented=>0},shift;
        push @created,$self;
        return $self;
    }
    sub add_button { $_[0]->{button}=[$_[1],$_[2]] }
    sub set_title { $_[0]->{title}=$_[1] }
    sub set_modal { $_[0]->{modal}=$_[1] }
    sub set_property { $_[0]->{properties}{$_[1]}=$_[2] }
    sub show_all { $_[0]->{shown}=1 }
    sub present { $_[0]->{presented}++ }
    sub signal_connect { $_[0]->{signals}{$_[1]}=$_[2] }
    sub destroy { my $s=shift; $s->{signals}{destroy}->($s) if $s->{signals}{destroy} }
}
{
    package Glib::Timeout;
    our (@callbacks,@delays);
    sub add { push @delays,$_[1]; push @callbacks,$_[2]; scalar @callbacks }
}
{
    package UpdateFixtureOwner;
    sub new { bless {signals=>{}},shift }
    sub signal_connect { $_[0]->{signals}{$_[1]}=$_[2] }
    sub destroy {
        my $self=shift;
        $self->{signals}{destroy}->($self) if $self->{signals}{destroy};
    }
}

subtest 'dialog appears immediately, avoids duplicate checks, shows result' => sub {
    no warnings 'redefine';
    local $ENV{GCJAV_ROOT}=$root;
    my ($starts,$cancelled)=(0,0);
    my $result;
    local *GCJavUpdateUI::_start_job=sub { $starts++; return {} };
    local *GCJavUpdateUI::_poll_job=sub { $result };
    local *GCJavUpdateUI::_cancel_job=sub { $cancelled++ };
    my $owner={};
    GCJavUpdateUI->show($owner,1);
    my $dialog=$Gtk3::MessageDialog::created[-1];
    ok($dialog->{shown},'shown before result');
    is($dialog->{modal},0,'nonmodal dialog');
    is_deeply($dialog->{button},['Cerrar','close'],'Spanish close button');
    like($dialog->{properties}{'secondary-text'},qr/Consultando/,'checking text');
    GCJavUpdateUI->show($owner,1);
    is($starts,1,'repeat click does not launch another worker');
    is($dialog->{presented},1,'existing dialog focused');
    my $poll=$Glib::Timeout::callbacks[-1];
    is($poll->(),1,'pending check leaves timer active');
    $result={status=>'stable_unavailable'};
    is($poll->(),0,'completed check stops timer');
    like($dialog->{properties}{'secondary-text'},qr/No hay una versión estable/,'honest unavailable message');
    $dialog->destroy;
    ok(!exists $owner->{gcjavUpdateState},'close clears finished state');
    is($cancelled,0,'finished worker not cancelled');
};
subtest 'closing and timing out do not open a replacement worker' => sub {
    no warnings 'redefine';
    local $ENV{GCJAV_ROOT}=$root;
    my ($starts,$cancels)=(0,0);
    my $result;
    local *GCJavUpdateUI::_start_job=sub { $starts++; return {} };
    local *GCJavUpdateUI::_poll_job=sub { $result };
    local *GCJavUpdateUI::_cancel_job=sub { $cancels++ };
    my $owner={};
    GCJavUpdateUI->show($owner,0);
    my $dialog=$Gtk3::MessageDialog::created[-1];
    is_deeply($dialog->{button},['Close','close'],'English close button');
    my $poll=$Glib::Timeout::callbacks[-1];
    $dialog->destroy;
    is($cancels,1,'closing requests cancellation');
    GCJavUpdateUI->show($owner,0);
    is($starts,1,'new request refused until process reaped');
    $result={status=>'cancelled'};
    is($poll->(),0,'cancelled worker reaped');
    ok(!exists($owner->{gcjavUpdateState}),'cancelled state cleared');
    $result=undef;
    GCJavUpdateUI->show($owner,0);
    $dialog=$Gtk3::MessageDialog::created[-1];
    $poll=$Glib::Timeout::callbacks[-1];
    $poll->() for 1..300;
    is($cancels,2,'timeout requests cancellation once');
    like($dialog->{properties}{'secondary-text'},qr/took too long/,'timeout displayed');
    $result={status=>'cancelled'};
    is($poll->(),0,'timer stops when child is reaped');
    like($dialog->{properties}{'secondary-text'},qr/took too long/,'timeout is not overwritten');
    $dialog->destroy;
};
subtest 'packaged and missing identity, worker launch errors are handled' => sub {
    no warnings 'redefine';
    my $starts=0;
    local *GCJavUpdateUI::_start_job=sub { $starts++; die 'fixture launch failure' };
    local $ENV{GCJAV_ROOT}=$root;
    my $owner={};
    write_raw($manifest,'fixture');
    unlink $marker or die $!;
    GCJavUpdateUI->show($owner,0);
    my $d=$Gtk3::MessageDialog::created[-1];
    like($d->{properties}{'secondary-text'},qr/own distribution channel/,'packaged channel message');
    is($starts,0,'no worker for packaged install');
    $d->destroy;
    unlink $manifest or die $!;
    write_raw($marker,'unrecognized');
    GCJavUpdateUI->show($owner,0);
    $d=$Gtk3::MessageDialog::created[-1];
    like($d->{properties}{'secondary-text'},qr/No authorized update channel/,'unsupported message');
    is($starts,0,'no worker for unknown install');
    $d->destroy;
    write_raw($marker,"JavKT9-Experimental1000\r\n");
    GCJavUpdateUI->show($owner,0);
    $d=$Gtk3::MessageDialog::created[-1];
    like($d->{properties}{'secondary-text'},qr/Could not check/,'launch error safely displayed');
    is($starts,1,'experimental worker attempted');
    $d->destroy;
};
subtest 'automatic check is delayed, once per session, and silent unless genuinely newer' => sub {
    no warnings 'redefine';
    local $ENV{GCJAV_ROOT}=$root;
    my ($starts,$result)=(0,undef);
    local *GCJavUpdateUI::_start_job=sub { $starts++; return {} };
    local *GCJavUpdateUI::_poll_job=sub { $result };
    local *GCJavUpdateUI::_cancel_job=sub {};
    for my $status (qw(stable_unavailable same_version local_newer http_error network_error
                       not_stable invalid_response worker_error cancelled)) {
        my $owner=UpdateFixtureOwner->new;
        my $dialogs=scalar @Gtk3::MessageDialog::created;
        my $timers=scalar @Glib::Timeout::callbacks;
        my $before=$starts;
        $result=undef;
        GCJavUpdateUI->schedule($owner,1);
        is($starts,$before,'no request at menu construction');
        is($Glib::Timeout::delays[-1],10000,'startup delay is ten seconds');
        GCJavUpdateUI->schedule($owner,1);
        is(scalar @Glib::Timeout::callbacks,$timers+1,'one startup timer');
        my $scheduled=$Glib::Timeout::callbacks[-1];
        is($scheduled->(),0,'startup timer is one shot');
        is($starts,$before+1,'one asynchronous check');
        is(scalar @Gtk3::MessageDialog::created,$dialogs,'no checking window at startup');
        my $poll=$Glib::Timeout::callbacks[-1];
        $result={status=>$status,latest_version=>'0.9.9'};
        is($poll->(),0,'worker timer stops');
        is(scalar @Gtk3::MessageDialog::created,$dialogs,"$status produced no popup");
        ok(!exists $owner->{gcjavUpdateState},'silent result clears state');
        GCJavUpdateUI->show($owner,1,1);
        is($starts,$before+1,'automatic repeat refused');
    }
};

subtest 'new stable notification recommends the official channel, never installs' => sub {
    no warnings 'redefine';
    local $ENV{GCJAV_ROOT}=$root;
    my $result;
    local *GCJavUpdateUI::_start_job=sub { {} };
    local *GCJavUpdateUI::_poll_job=sub { $result };
    local *GCJavUpdateUI::_cancel_job=sub {};
    my $owner=UpdateFixtureOwner->new;
    my $dialogs=scalar @Gtk3::MessageDialog::created;
    GCJavUpdateUI->schedule($owner,1);
    $Glib::Timeout::callbacks[-1]->();
    is(scalar @Gtk3::MessageDialog::created,$dialogs,'no window while waiting');
    $result={status=>'reference_newer',latest_version=>'1.2.3'};
    is($Glib::Timeout::callbacks[-1]->(),0,'poll completes');
    is(scalar @Gtk3::MessageDialog::created,$dialogs+1,'one new-release popup');
    my $d=$Gtk3::MessageDialog::created[-1];
    is($d->{title},'Nueva versión disponible','localized notification title');
    like($d->{properties}{'secondary-text'},qr/1\.2\.3.*Recomendamos actualizar.*canal oficial/s,'version and recommendation');
    like($d->{properties}{'secondary-text'},qr/experimental.*no se instalará nada/s,'experimental restriction visible');
    is_deeply($d->{button},['Cerrar','close'],'only close button');
    $d->destroy;
    GCJavUpdateUI->show($owner,1,1);
    is(scalar @Gtk3::MessageDialog::created,$dialogs+1,'no repeated automatic popup during session');
};

subtest 'manual check before or during startup check never duplicates a worker' => sub {
    no warnings 'redefine';
    local $ENV{GCJAV_ROOT}=$root;
    my ($starts,$result)=(0,undef);
    local *GCJavUpdateUI::_start_job=sub { $starts++; return {} };
    local *GCJavUpdateUI::_poll_job=sub { $result };
    local *GCJavUpdateUI::_cancel_job=sub {};
    my $owner=UpdateFixtureOwner->new;
    GCJavUpdateUI->schedule($owner,0);
    my $scheduled=$Glib::Timeout::callbacks[-1];
    GCJavUpdateUI->show($owner,0);
    my $d=$Gtk3::MessageDialog::created[-1];
    $result={status=>'same_version',latest_version=>'0.9.9.1'};
    $Glib::Timeout::callbacks[-1]->();
    $d->destroy;
    $scheduled->();
    is($starts,1,'manual completion suppresses delayed automatic request');

    $result=undef;
    $owner=UpdateFixtureOwner->new;
    GCJavUpdateUI->schedule($owner,0);
    $Glib::Timeout::callbacks[-1]->();
    my $poll=$Glib::Timeout::callbacks[-1];
    GCJavUpdateUI->show($owner,0);
    is($starts,2,'manual joins background worker without starting another');
    $d=$Gtk3::MessageDialog::created[-1];
    like($d->{properties}{'secondary-text'},qr/Checking official/,'existing check shown on request');
    $result={status=>'stable_unavailable'};
    $poll->();
    like($d->{properties}{'secondary-text'},qr/No stable release/,'manual receives real shared result');
    $d->destroy;
};

subtest 'startup refuses packaged or unknown roots and cancels on window destruction' => sub {
    no warnings 'redefine';
    local $ENV{GCJAV_ROOT}=$root;
    my ($starts,$cancels,$result)=(0,0,undef);
    local *GCJavUpdateUI::_start_job=sub { $starts++; return {} };
    local *GCJavUpdateUI::_poll_job=sub { $result };
    local *GCJavUpdateUI::_cancel_job=sub { $cancels++ };
    my $timers=scalar @Glib::Timeout::callbacks;
    write_raw($manifest,'fixture');
    unlink $marker or die $!;
    GCJavUpdateUI->schedule(UpdateFixtureOwner->new,0);
    is(scalar @Glib::Timeout::callbacks,$timers,'no Store timer');
    unlink $manifest or die $!;
    GCJavUpdateUI->schedule(UpdateFixtureOwner->new,0);
    is(scalar @Glib::Timeout::callbacks,$timers,'no unidentified timer');
    write_raw($marker,"JavKT9-Experimental1000\r\n");

    my $owner=UpdateFixtureOwner->new;
    GCJavUpdateUI->schedule($owner,0);
    my $scheduled=$Glib::Timeout::callbacks[-1];
    $owner->destroy;
    $scheduled->();
    is($starts,0,'closed window prevents delayed launch');

    $owner=UpdateFixtureOwner->new;
    GCJavUpdateUI->schedule($owner,0);
    $Glib::Timeout::callbacks[-1]->();
    my $poll=$Glib::Timeout::callbacks[-1];
    my $dialogs=scalar @Gtk3::MessageDialog::created;
    $owner->destroy;
    is($cancels,1,'closing main window cancels silent worker');
    $result={status=>'reference_newer',latest_version=>'1.2.3'};
    $poll->();
    is(scalar @Gtk3::MessageDialog::created,$dialogs,'no popup after window closed');
};

subtest 'menu exposes manual action with stock icon and guarded delayed scheduling' => sub {
    my $menu="$FindBin::Bin/../app/lib/gcstar/GCMenu.pm";
    open my $fh,'<:raw',$menu or die $!;
    my $source=do {local $/; <$fh>};
    close $fh;
    my ($block)=$source =~ /(#[^\r\n]*manual release discovery.*?\$self->\{menuHelp\}->append\(\$updates\);)/s;
    ok(defined($block),'manual update action installed');
    like($block,qr/Check for updates/,'English label');
    like($block,qr/Buscar actualizaciones/,'Spanish label');
    like($block,qr/signal_connect\('activate'.*?require GCJavUpdateUI;.*?GCJavUpdateUI->show/s,'manual action uses update UI');
    like($block,qr/Gtk3::ImageMenuItem->new_with_mnemonic/,'native image menu item');
    like($block,qr/new_from_stock\('gtk-refresh', 'menu'\)/,'native update icon');
    like($block,qr/set_always_show_image\(1\)/,'icon always visible');
    like($source,qr/eval\s*\{\s*require GCJavUpdateUI;\s*GCJavUpdateUI->schedule/s,'startup schedules safely');
    unlike($block,qr/GCUpdater|GCRealUpdater|downloadFile/,'no inherited updater or direct download');
};
done_testing;
