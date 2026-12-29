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
{
    package Glib::IO::AppInfo;
    sub launch_default_for_uri { push @calls, ['gio',@_]; return 1 }
}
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

subtest 'default browser receives one validated URI through GIO' => sub {
    @calls=();
    is(GCJavExternalOpen::open_web($url,undef),'opened','default launch accepted');
    is_deeply(\@calls,[['gio',$url,undef]],'exact URI, no command string');
    @calls=();
    is(GCJavExternalOpen::open_web($url,''),'opened','empty preference uses default');
    is_deeply(\@calls,[['gio',$url,undef]],'one native call');
};

subtest 'default handler errors never retry or fall back to a shell' => sub {
    @calls=();
    no warnings 'redefine';
    local *Glib::IO::AppInfo::launch_default_for_uri = sub {
        push @calls,['error',@_]; die "native handler failure";
    };
    local *GCJavExternalOpen::_spawn_browser = sub { push @calls,['spawn',@_]; 1 };
    is(GCJavExternalOpen::open_web($url,undef),'open_failed','exception contained');
    is_deeply(\@calls,[['error',$url,undef]],'no fallback');
    local *Glib::IO::AppInfo::launch_default_for_uri = sub { 0 };
    is(GCJavExternalOpen::open_web($url,undef),'open_failed','false result reported');
};

subtest 'custom browser is a validated existing executable, not a command' => sub {
    @calls=();
    no warnings 'redefine';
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
    my ($branch)=$launch =~ /(if \(\$\^O eq 'MSWin32' && \$format eq 'url'\).*?)(?=\n        my \$command;)/s;
    ok($branch,'Windows URL branch present before legacy dispatch');
    like($branch,qr/GCJavExternalOpen::open_web\(\$file,\$browser\)/,'validated dispatch');
    like($branch,qr/\$self->_afterExternalLaunch;\s*return 1;/,'successful web open exits early');
    like($branch,qr/\$dialog->destroy;\s*return;/,'blocked web open exits early');
    unlike($branch,qr/\bsystem\b|\bexec\b|\bstart\b/,'no shell in new branch');
    like($launch,qr/\$format eq 'image'/,'internal image viewer retained');
    like($launch,qr/\$format eq 'video'/,'local video behavior not modified in this step');
};

done_testing;
