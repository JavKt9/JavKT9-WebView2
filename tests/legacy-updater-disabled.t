use strict;
use warnings;
use FindBin;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use File::Copy qw(copy);
use File::Spec;
use IPC::Open3;
use Symbol qw(gensym);

# Run the exact shipped launcher source in a private fixture, with the GUI and
# command execution dependencies stubbed. No actual profile, collection or
# update server is used; the legacy module is tested independently.
my $source = $ENV{JAVKT9_UPDATER_CLI_TEST_SOURCE}
    || "$FindBin::Bin/../app/bin/gcstar";
my $module = "$FindBin::Bin/../app/lib/gcstar/GCUpdater.pm";
my $message = qr/The legacy GCstar updater is disabled in JavKT9/;

sub write_raw {
    my ($file, $content) = @_;
    open my $fh, '>:raw', $file or die "Cannot create $file: $!";
    print {$fh} $content or die "Cannot write $file: $!";
    close $fh or die "Cannot close $file: $!";
}
sub read_raw {
    my ($file) = @_;
    open my $fh, '<:raw', $file or die "Cannot read $file: $!";
    my $content = do { local $/; <$fh> };
    close $fh;
    return $content;
}
my $root = tempdir(CLEANUP => 1);
my $bin = File::Spec->catdir($root, 'app', 'bin');
my $lib = File::Spec->catdir($root, 'app', 'lib', 'gcstar');
my $home = File::Spec->catdir($root, 'home');
make_path($bin, $lib, $home);
my $script = File::Spec->catfile($bin, 'gcstar');
copy($source, $script) or die "Cannot copy launcher: $!";
my $marker = File::Spec->catfile($lib, 'protected.pm');
write_raw($marker, 'original program bytes');

# Trap loading the legacy updater in the CLI, even if the module were restored.
write_raw(File::Spec->catfile($lib,'GCUpdater.pm'), <<'STUB');
package GCUpdater;
BEGIN { die "LEGACY MODULE LOADED\n" }
1;
STUB
write_raw(File::Spec->catfile($lib,'GCOptions.pm'), <<'STUB');
package GCOptionLoader;
sub new { bless {}, shift }
sub getFullLang { 'C' }
sub lang { 'C' }
sub file { print "FIXTURE FILE OPENED\n" }
1;
STUB
write_raw(File::Spec->catfile($lib,'GCCommandLine.pm'), <<'STUB');
package GCCommandExecution;
sub new { bless {}, shift }
sub listPlugins { print "FIXTURE PLUGIN LIST\n" }
sub setFields {}
sub import { print "FIXTURE IMPORT\n" }
sub open {}
sub load { print "FIXTURE DOWNLOAD\n" }
sub export { print "FIXTURE EXPORT\n" }
sub save { print "FIXTURE SAVE\n" }
1;
STUB
write_raw(File::Spec->catfile($lib,'GCPlugins.pm'), "package GCPlugins; 1;\n");
write_raw(File::Spec->catfile($lib,'Gtk3.pm'), <<'STUB');
package Gtk3;
sub init {}
sub main { print "FIXTURE UI STARTED\n" }
1;
STUB
write_raw(File::Spec->catfile($lib,'GCMainWindow.pm'), <<'STUB');
package GCFrame;
sub new { bless {}, shift }
1;
STUB

sub cli {
    my (@args) = @_;
    local %ENV = %ENV;
    $ENV{HOME} = $home;
    $ENV{APPDATA} = $home;
    $ENV{LOCALAPPDATA} = $home;
    $ENV{JAVKT9_PROFILE_DIR} = 'JavKT9UpdaterTest';
    $ENV{XDG_CONFIG_HOME} = File::Spec->catdir($home,'config');
    $ENV{XDG_DATA_HOME} = File::Spec->catdir($home,'data');
    $ENV{GCS_PROFILING} = 1; # Skip the background search process.
    delete @ENV{qw(PAR_TEMP PERL5OPT)};
    my $err = gensym;
    my $pid = open3(my $in, my $out, $err, $^X, $script, @args);
    close $in;
    my $stdout = do { local $/; <$out> } // '';
    my $stderr = do { local $/; <$err> } // '';
    close $out;
    close $err;
    waitpid($pid, 0);
    my $status = $? >> 8;
    my $log = File::Spec->catfile($home,'JavKT9UpdaterTest','gcstar.log');
    my $output = $stdout.$stderr;
    $output .= read_raw($log) if -f $log && $^O =~ /win32/i;
    return ($status, $output);
}
sub rejected {
    my (@args) = @_;
    my ($status, $output) = cli(@args);
    is($status, 1, 'legacy request exits with explicit failure');
    like($output, $message, 'explains migration to official JavKT9 releases');
    unlike($output, qr/LEGACY MODULE LOADED|FIXTURE (?:UI|IMPORT|DOWNLOAD|EXPORT|SAVE)/,
        'no updater, GUI or collection operation invoked');
    is(read_raw($marker), 'original program bytes', 'installation file unchanged');
    ok(!-e File::Spec->catfile($lib,'list_modified_files.txt'), 'no remote index saved');
}

subtest 'both update flags fail closed' => sub {
    rejected('--update');
    rejected('-u');
};

subtest 'old update switches and mixed execute request cannot bypass block' => sub {
    rejected('--update','--all');
    rejected('-ua');
    rejected('--update','--website','fixture','--noproxy');
    rejected('--update','--execute','--download','fixture');
};

subtest 'help no longer advertises legacy update functionality' => sub {
    my ($status,$output)=cli('--help');
    is($status,1,'existing help exit behavior retained');
    like($output,qr/--update\s+Disabled in JavKT9/, 'legacy option marked disabled');
    unlike($output,qr/Update all components|Tell GCstar to look for available updates/,
        'obsolete instructions removed');
    like($output,qr/--download TITLE/,'normal download help retained');
};

subtest 'version and ordinary application startup retained' => sub {
    my ($status,$output)=cli('--version');
    is($status,0,'version succeeds');
    like($output,qr/GCstar 1\.8\.1/,'existing core version reported');
    ($status,$output)=cli();
    is($status,0,'normal start succeeds with GUI fixtures');
    like($output,qr/FIXTURE UI STARTED/,'normal start reaches application UI');
    ($status,$output)=cli('sample.gcs');
    is($status,0,'collection startup succeeds');
    like($output,qr/FIXTURE FILE OPENED/,'collection operand retained');
};

subtest 'ordinary non-interactive operations retained' => sub {
    my ($status,$output)=cli('--execute','--collection','fixture','--list-plugins');
    is($status,0,'list plugins succeeds');
    like($output,qr/FIXTURE PLUGIN LIST/,'plugin listing reached');
    ($status,$output)=cli('--execute','--website','fixture','--download','sample');
    is($status,0,'metadata download command succeeds in fixture');
    like($output,qr/FIXTURE DOWNLOAD/,'normal download handler reached');
    like($output,qr/FIXTURE SAVE/,'save handler reached');
    ($status,$output)=cli('--execute','--import','fixture','--export','fixture','sample.gcs');
    is($status,0,'import/export succeeds in fixture');
    like($output,qr/FIXTURE IMPORT/,'import handler reached');
    like($output,qr/FIXTURE EXPORT/,'export handler reached');
};

subtest 'legacy module rejects constructors and direct calls' => sub {
    require $module;
    my $fake_real = bless {baseInstallation=>$lib.'/'},'GCRealUpdater';
    my $fake_text = bless {updater=>$fake_real},'GCTextUpdater';
    my @calls = (
        ['real constructor', sub { GCRealUpdater->new({},$lib,{all=>1},'1') }],
        ['text constructor', sub { GCTextUpdater->new({},$lib,{all=>1},1,'1') }],
        ['createBrowser', sub { $fake_real->createBrowser }],
        ['getIndex', sub { $fake_real->getIndex }],
        ['updateNext', sub { $fake_real->updateNext }],
        ['total', sub { $fake_real->total }],
        ['getNextFile', sub { $fake_real->getNextFile }],
        ['checkFile', sub { $fake_real->checkFile('fixture') }],
        ['update', sub { $fake_text->update }],
        ['abort', sub { $fake_real->abort('fixture') }],
    );
    foreach my $entry (@calls) {
        my ($name,$call)=@$entry;
        my $ok=eval { $call->(); 1 };
        ok(!$ok,"$name rejected");
        like($@,$message,"$name gives clear diagnostic");
    }
    ok(!exists $INC{'LWP.pm'} && !exists $INC{'LWP/UserAgent.pm'},
        'legacy module does not load network client');
    is(read_raw($marker),'original program bytes','module leaves installation unchanged');
    ok(!-e File::Spec->catfile($lib,'list_modified_files.txt'), 'module creates no index');
};
done_testing;
