use strict;
use warnings;
use utf8;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../app/lib/gcstar";
use GCJavExternalOpen;

# No real browser, network access, command interpreter or external process
# is used by the automated suite.
my @calls;
my $ps_exe='C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
my $url = 'https://example.com/path?q=one%20two&n=2#fragment';

subtest 'ordinary web URLs preserve the complete query and fragment' => sub {
    for my $value (
        $url, 'http://localhost:8080/', 'HTTPS://EXAMPLE.COM/',
        'https://127.0.0.1/', 'https://[::1]:443/',
        'https://example.com/?issue[title]=hello&description=%22yes%22',
        'https://example.com/a?x=%25&y=(ok)',
        'https://xn--bcher-kva.example/',
    ) {
        is(GCJavExternalOpen::web_url($value),$value,"preserved $value");
    }
    is(GCJavExternalOpen::web_url('https://example.com/niño'),
        'https://example.com/ni%C3%B1o','Unicode path encoded');
};

subtest 'non-web, malformed and ambiguous targets never launch' => sub {
    @calls=();
    no warnings 'redefine';
    local *GCJavExternalOpen::_spawn_browser = sub { push @calls,['spawn',@_]; 1 };
    local *GCJavExternalOpen::_powershell_path = sub { $ps_exe };
    local *GCJavExternalOpen::_run_powershell = sub { push @calls,['ps',@_]; 0 };
    for my $bad (
        undef,'',[], 'example.com', '//example.com', 'ftp://example.com/',
        'file:///C:/test.exe', 'javascript:void(0)', 'data:text/plain,hello',
        'ms-settings:privacy', 'https:///example.com', 'https://',
        'https://user:password@example.com/', 'https://example.com@other.example/',
        'https://example.com:65536/', 'https://example.com:0/',
        'https://example.com:abc/', 'https://example..com/',
        'https://-example.com/', 'https://example.com./' . chr(0),
        'https://example.com/a b', "https://example.com/\r\n",
        'https://example.com/"extra"', 'https://example.com/\\other',
        'https://example.com/%5Cextra', 'https://example.com/%00',
        'https://example.com/%0d%0a', 'https://example.com/%7f',
        'https://example.com/%GG', 'https://%65xample.com/',
        'https://example.com/' . ('a' x 9000),
    ) {
        is(GCJavExternalOpen::open_web($bad,undef),'invalid_url','refused invalid target');
    }
    is_deeply(\@calls,[],'no launch for any rejected URL');
};

subtest 'adapter path is derived from the Windows system directory' => sub {
    @calls=();
    no warnings 'redefine';
    no warnings 'once';
    local $INC{'Win32.pm'}=__FILE__;
    local *Win32::GetFolderPath=sub {
        push @calls,[$_[0]];
        return 'C:\Windows\System32';
    };
    local *GCJavExternalOpen::_native_browser_path=sub { $_[0] };
    local *GCJavExternalOpen::_is_file=sub { $_[0] eq $ps_exe };
    local $ENV{PATH}='D:\untrusted';
    is(GCJavExternalOpen::_powershell_path(),$ps_exe,'fixed OS path identified');
    is_deeply(\@calls,[[0x0025]],'only Windows system folder queried');
    local *GCJavExternalOpen::_is_file=sub { 0 };
    is(GCJavExternalOpen::_powershell_path(),undef,'missing OS executable not searched in PATH');
};

subtest 'default browser passes only data through a fixed Windows adapter' => sub {
    @calls=();
    no warnings 'redefine';
    local *GCJavExternalOpen::_powershell_path=sub { $ps_exe };
    local *GCJavExternalOpen::_run_powershell=sub {
        push @calls,[$ENV{JAVKT9_OPEN_WEB_URI},@_];
        return 0;
    };
    local $ENV{JAVKT9_OPEN_WEB_URI}='previous value';
    is(GCJavExternalOpen::open_web($url,undef),'opened','default launch accepted');
    is(scalar @calls,1,'one native call');
    is($calls[0][0],$url,'exact URI passed as environment data');
    is($calls[0][1],$ps_exe,'explicit OS executable');
    is_deeply([@{$calls[0]}[2..7]],['-NoLogo','-NoProfile','-NonInteractive',
        '-WindowStyle','Hidden','-Command'],'fixed process arguments');
    is(scalar @{$calls[0]},9,'one script argument only');
    my $script=$calls[0][-1];
    like($script,qr/\$info\.FileName = \$env:JAVKT9_OPEN_WEB_URI/,'native FileName uses data');
    like($script,qr/\$info\.UseShellExecute = \$true/,'default Windows association');
    unlike($script,qr/\Q$url\E/,'target never interpolated into source');
    unlike($script,qr/Invoke-Expression|Start-Process|cmd\.exe/,'no dynamic command evaluation');
    is($ENV{JAVKT9_OPEN_WEB_URI},'previous value','environment restored');
    my $other='https://example.com/?value=%22&other=2';
    is(GCJavExternalOpen::open_web($other,''),'opened','empty preference uses default');
    is($calls[1][0],$other,'second URI preserved');
    is_deeply([@{$calls[0]}[1..$#{$calls[0]}]],[@{$calls[1]}[1..$#{$calls[1]}]],
        'identical executable and source regardless of target');
};

subtest 'missing adapter or failed process never retries or falls back' => sub {
    @calls=();
    no warnings 'redefine';
    local *GCJavExternalOpen::_powershell_path=sub { undef };
    local *GCJavExternalOpen::_run_powershell=sub { push @calls,['ps',@_]; 0 };
    local *GCJavExternalOpen::_spawn_browser=sub { push @calls,['spawn',@_]; 1 };
    is(GCJavExternalOpen::open_web($url,undef),'open_failed','missing adapter refused');
    is_deeply(\@calls,[],'no other launcher');
    local *GCJavExternalOpen::_powershell_path=sub { $ps_exe };
    local *GCJavExternalOpen::_run_powershell=sub { push @calls,['ps',@_]; 256 };
    is(GCJavExternalOpen::open_web($url,undef),'open_failed','nonzero exit rejected');
    is(scalar @calls,1,'no retry');
    local *GCJavExternalOpen::_run_powershell=sub { die "process failure" };
    is(GCJavExternalOpen::open_web($url,undef),'open_failed','exception contained');
    local *GCJavExternalOpen::_run_powershell=sub { -1 };
    is(GCJavExternalOpen::open_web($url,undef),'open_failed','failure to spawn rejected');
};

subtest 'custom browser is a validated existing executable, not a command' => sub {
    @calls=();
    no warnings 'redefine';
    local *GCJavExternalOpen::_default_browser = sub { push @calls,['unexpected default']; 0 };
    local *GCJavExternalOpen::_native_browser_path = sub { $_[0] };
    local *GCJavExternalOpen::_is_file = sub { 1 };
    local *GCJavExternalOpen::_spawn_browser = sub { push @calls,['spawn',@_]; 1 };
    my $exe='C:\\Program Files\\Browser\\browser.exe';
    is(GCJavExternalOpen::open_web($url,$exe),'opened','custom browser retained');
    is_deeply(\@calls,[['spawn',$exe,$url]],'executable and URL separate');
    @calls=();
    for my $bad (
        'browser', 'browser.exe', 'C:browser.exe', 'C:\\browser.bat',
        'C:\\browser.cmd', 'C:\\browser.exe --new-window',
        '"C:\\browser.exe"', 'C:\\browser.exe" "other.exe',
        '\\\\remote\\share\\browser.exe',
        'C:\\dir\\..\\browser.exe',
        'C:\\dir.\\browser.exe', 'C:\\dir\\browser.exe:stream.exe',
        [],
    ) {
        is(GCJavExternalOpen::open_web($url,$bad),'invalid_browser','refused unsafe browser setting');
    }
    is_deeply(\@calls,[],'invalid settings never launch or fall back');
    local *GCJavExternalOpen::_is_file = sub { 0 };
    is(GCJavExternalOpen::open_web($url,$exe),'invalid_browser','missing executable refused');
    is_deeply(\@calls,[],'missing executable never launched');
};

subtest 'custom launch failure does not fall back' => sub {
    @calls=();
    no warnings 'redefine';
    local *GCJavExternalOpen::_default_browser = sub { push @calls,['unexpected default']; 0 };
    local *GCJavExternalOpen::_native_browser_path = sub { $_[0] };
    local *GCJavExternalOpen::_is_file = sub { 1 };
    local *GCJavExternalOpen::_spawn_browser = sub { push @calls,['spawn',@_]; 0 };
    my $exe='D:/Browser/browser.exe';
    is(GCJavExternalOpen::open_web($url,$exe),'open_failed','failed native spawn reported');
    is_deeply(\@calls,[['spawn',$exe,$url]],'no fallback');
};

subtest 'native custom launch uses explicit executable and one quoted argument' => sub {
    @calls=();
    no warnings 'redefine';
    no warnings 'once';
    local $INC{'Win32.pm'}=__FILE__;
    local *Win32::Spawn=sub {
        push @calls,['native',$_[0],$_[1]];
        $_[2]=12345;
        return 1;
    };
    my $exe='C:\Program Files\Browser\browser.exe';
    ok(GCJavExternalOpen::_spawn_browser($exe,$url),'native launch reported success');
    is_deeply(\@calls,[['native',$exe,'"'.$exe.'" "'.$url.'"']],
        'explicit executable and exactly one quoted URL');
};

subtest 'Windows URL calls are routed before the old launcher' => sub {
    my $path="$FindBin::Bin/../app/lib/gcstar/GCMainWindow.pm";
    open my $fh,'<:raw',$path or die $!;
    local $/;
    my $src=<$fh>;
    close $fh;
    like($src,qr/use GCJavExternalOpen \(\);/,'secure opener imported');
    my ($launch)=$src =~ /(sub launch\s*\{.*?)(?=\n    sub _afterExternalLaunch)/s;
    ok($launch,'actual launch method located');
    my ($branch)=$launch =~ /(if \(\$\^O eq 'MSWin32' && \$format eq 'url'\).*?)(?=\n        # Media and other external targets)/s;
    ok($branch,'Windows URL branch present before legacy dispatch');
    like($branch,qr/GCJavExternalOpen::open_web\(\$file,\$browser\)/,'validated dispatch');
    like($branch,qr/\$self->_afterExternalLaunch;\s*return 1;/,'successful web open exits early');
    like($branch,qr/\$dialog->destroy;\s*return;/,'blocked web open exits early');
    unlike($branch,qr/\bsystem\b|\bexec\b|\bstart\b/,'no shell in new branch');
    like($launch,qr/\$format eq 'image'/,'internal image viewer retained');
    like($launch,qr/\$format eq 'video'/,'video-specific player preference remains available');
};

done_testing;
