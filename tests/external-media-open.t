use strict;
use warnings;
use utf8;
use Test::More;
use FindBin;
use Encode ();
use MIME::Base64 ();
use lib "$FindBin::Bin/../app/lib/gcstar";
use GCJavExternalOpen;

my @calls;
my $file='D:\Películas & más\Copia (2026) 100%.MP4';
my $player='C:\Program Files\Reproductor\player.exe';
my $ps='C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe';

subtest 'ordinary drive paths and common media types remain supported' => sub {
    for my $test (
        [$file,'video',$file],
        ['E:/Movies/one.mkv','video','E:\Movies\one.mkv'],
        ['Z:/NAS/one.webm','video','Z:\NAS\one.webm'],
        ['C:\Video\uno.avi','video','C:\Video\uno.avi'],
        ['E:/Video/uno.m2ts','video','E:\Video\uno.m2ts'],
        ['D:/Audio/uno.wav','audio','D:\Audio\uno.wav'],
        ['D:/Audio/uno.flac','audio','D:\Audio\uno.flac'],
        ['F:/Libros/uno.pdf','ebook','F:\Libros\uno.pdf'],
        ['F:/Libros/uno.epub','ebook','F:\Libros\uno.epub'],
    ) {
        is(GCJavExternalOpen::media_path($test->[0],$test->[1]),$test->[2],
            "accepted $test->[1] path");
    }
};

subtest 'executable, ambiguous and indirect targets never reach any launcher' => sub {
    @calls=();
    no warnings 'redefine';
    local *GCJavExternalOpen::_open_local_media=sub { push @calls,['local',@_]; 'opened' };
    local *GCJavExternalOpen::open_web=sub { push @calls,['web',@_]; 'opened' };
    for my $bad (
        undef,'',[], 'movie.mp4','D:movie.mp4','\movie.mp4',
        '\\\\nas\share\movie.mp4','\\\\?\D:\movie.mp4','\\\\.\D:\movie.mp4',
        'file:///D:/movie.mp4','ftp://example.com/movie.mp4',
        'D:\movie.exe','D:\movie.mp4.exe','D:\movie.cmd','D:\movie.bat',
        'D:\movie.ps1','D:\movie.vbs','D:\movie.lnk','D:\movie.url',
        'D:\movie.scr','D:\movie.msi','D:\movie.iso','D:\movie.swf',
        'D:\movie.mp4:other','D:\movie.mp4 ','D:\movie.mp4.',
        'D:\folder.\movie.mp4','D:\..\movie.mp4','D:\.\movie.mp4',
        'D:\folder\\\\movie.mp4','D:\NUL.mp4','D:\COM1.mp4','D:\LPT2 .mp4',
        'D:\AUX\movie.mp4','D:\COM¹.mp4','D:\movie".mp4',"D:\\bad\x00.mp4",
        'D:\movie?.mp4','D:\movie*.mp4',
        'D:\movie.m3u','D:\movie.pdf',
    ) {
        is(GCJavExternalOpen::open_media($bad,'video',undef),'invalid_file','unsafe video refused');
    }
    for my $bad ('D:\list.m3u','D:\list.asx','D:\disc.iso','D:\app.bin','D:\file.mp4') {
        is(GCJavExternalOpen::open_media($bad,'audio',undef),'invalid_file','unsafe audio refused');
    }
    for my $bad ('D:\book.chm','D:\book.html','D:\book.doc','D:\book.ps','D:\book.exe') {
        is(GCJavExternalOpen::open_media($bad,'ebook',undef),'invalid_file','active or unsupported document refused');
    }
    for my $format ('program','file','directory','unknown',undef,[]) {
        is(GCJavExternalOpen::open_media($file,$format,undef),'unsupported_format',
            'generic/program launch blocked even for media-looking filename');
    }
    is_deeply(\@calls,[],'no launch for any refused target');
};

subtest 'custom player setting is a single local executable, not a command' => sub {
    @calls=();
    no warnings 'redefine';
    local *GCJavExternalOpen::_open_local_media=sub { push @calls,[@_]; 'opened' };
    is(GCJavExternalOpen::open_media($file,'video',undef),'opened','default association selected');
    is(GCJavExternalOpen::open_media($file,'video',''),'opened','empty preference selects default');
    is(GCJavExternalOpen::open_media($file,'video',$player),'opened','custom player selected');
    is_deeply(\@calls,[[$file,undef],[$file,undef],[$file,$player]],'dispatch uses path data only');
    @calls=();
    for my $bad (
        'vlc.exe','C:vlc.exe','C:\vlc.cmd','C:\vlc.exe --flag',
        '"C:\vlc.exe"','C:\vlc.exe:payload','\\\\nas\share\vlc.exe',
        'C:\folder\..\vlc.exe','C:\NUL.exe',[],
    ) {
        is(GCJavExternalOpen::open_media($file,'video',$bad),'invalid_player','invalid player preference refused');
    }
    is_deeply(\@calls,[],'invalid player never falls back');
};

subtest 'HTTP and HTTPS media streams use the verified web opener' => sub {
    @calls=();
    no warnings 'redefine';
    local *GCJavExternalOpen::open_web=sub { push @calls,[@_]; 'opened' };
    local *GCJavExternalOpen::_open_local_media=sub { push @calls,['unexpected local']; 'opened' };
    my $url='https://example.com/video.mp4?x=1&y=2';
    is(GCJavExternalOpen::open_media($url,'video',$player),'opened','remote video retained');
    is(GCJavExternalOpen::open_media('http://example.com/music.ogg','audio',undef),'opened','HTTP audio retained');
    is_deeply(\@calls,[[$url,$player],['http://example.com/music.ogg',undef]],
        'only validated web opener used');
    local *GCJavExternalOpen::open_web=sub { 'invalid_browser' };
    is(GCJavExternalOpen::open_media($url,'video','not-a-path'),'invalid_player',
        'stream player error translated');
    local *GCJavExternalOpen::open_web=sub { 'invalid_url' };
    is(GCJavExternalOpen::open_media('https://bad','video',undef),'invalid_url','web rejection retained');
};

subtest 'Unicode filenames are passed as data and never interpolated into native code' => sub {
    @calls=();
    no warnings 'redefine';
    local *GCJavExternalOpen::_powershell_path=sub { $ps };
    local *GCJavExternalOpen::_run_powershell=sub {
        push @calls,[$ENV{JAVKT9_OPEN_MEDIA_FILE},$ENV{JAVKT9_OPEN_MEDIA_PLAYER},@_];
        return 0;
    };
    local $ENV{JAVKT9_OPEN_MEDIA_FILE}='old-file';
    local $ENV{JAVKT9_OPEN_MEDIA_PLAYER}='old-player';
    is(GCJavExternalOpen::open_media($file,'video',$player),'opened','launch result forwarded');
    is(scalar @calls,1,'only one process invocation');
    is(Encode::decode('UTF-8',MIME::Base64::decode_base64($calls[0][0])),$file,'full Unicode filename and metacharacters preserved');
    is(Encode::decode('UTF-8',MIME::Base64::decode_base64($calls[0][1])),$player,'configured executable data preserved');
    is($calls[0][2],$ps,'explicit fixed system executable');
    is_deeply([@{$calls[0]}[3..8]],['-NoLogo','-NoProfile','-NonInteractive','-WindowStyle','Hidden','-Command'],
        'fixed launch flags');
    is(scalar @{$calls[0]},10,'one constant code argument');
    my $script=$calls[0][-1];
    unlike($script,qr/\Q$file\E|\Q$player\E/,'untrusted target not in program text');
    unlike($script,qr/Invoke-Expression|Start-Process|cmd\.exe/,'no dynamic shell evaluation');
    like($script,qr/\[IO\.FileAttributes\]::ReparsePoint/,'file reparse points rejected');
    like($script,qr/\[IO\.FileAttributes\]::Directory/,'directories rejected');
    like($script,qr/\$a -eq 77 -and \$b -eq 90/,'MZ executable signature rejected');
    like($script,qr/\$info\.UseShellExecute = \$false/,'explicit player is started directly');
    like($script,qr/\$info\.Arguments = \[string\]\[char\]34 \+ \$file \+ \[char\]34/,'one quoted file argument');
    like($script,qr/\$info\.UseShellExecute = \$true/,'default association used for media, not a command');
    is(GCJavExternalOpen::open_media('E:\\Another movie.mkv','video',undef),'opened','different file works');
    is($calls[1][1],'','default player data empty');
    is_deeply([@{$calls[0]}[2..9]],[@{$calls[1]}[2..9]],'identical program source for different targets');
    is($ENV{JAVKT9_OPEN_MEDIA_FILE},'old-file','file environment restored');
    is($ENV{JAVKT9_OPEN_MEDIA_PLAYER},'old-player','player environment restored');
};

subtest 'native error outcomes fail closed without retries or fallback' => sub {
    @calls=();
    no warnings 'redefine';
    local *GCJavExternalOpen::_powershell_path=sub { $ps };
    local *GCJavExternalOpen::open_web=sub { push @calls,['unexpected web']; 'opened' };
    for my $case ([2,'invalid_file'],[3,'missing_file'],[4,'invalid_player'],[1,'open_failed'],[17,'open_failed']) {
        @calls=();
        local *GCJavExternalOpen::_run_powershell=sub { push @calls,[@_]; $case->[0]<<8 };
        is(GCJavExternalOpen::open_media($file,'video',undef),$case->[1],'exit status handled');
        is(scalar @calls,1,'no silent fallback or retry');
    }
    local *GCJavExternalOpen::_run_powershell=sub { -1 };
    is(GCJavExternalOpen::open_media($file,'video',undef),'open_failed','spawn failure');
    local *GCJavExternalOpen::_run_powershell=sub { die 'failure' };
    is(GCJavExternalOpen::open_media($file,'video',undef),'open_failed','transport exception contained');
    local *GCJavExternalOpen::_powershell_path=sub { undef };
    is(GCJavExternalOpen::open_media($file,'video',undef),'open_failed','missing adapter refused');
};

subtest 'all Windows external targets leave before the non-Windows legacy branch' => sub {
    open my $fh,'<:raw',"$FindBin::Bin/../app/lib/gcstar/GCMainWindow.pm" or die $!;
    local $/;
    my $src=<$fh>;
    close $fh;
    my ($launch)=$src =~ /(sub launch\s*\{.*?)(?=\n    sub _afterExternalLaunch)/s;
    ok($launch,'launch method located');
    my ($branch)=$launch =~ /(if \(\$\^O eq 'MSWin32' && \$format ne 'image'\).*?)(?=\n        my \$command;)/s;
    ok($branch,'all non-image Windows formats checked before legacy path');
    like($branch,qr/GCJavExternalOpen::open_media\(\$file,\$format,\$player\)/,'secure media dispatch');
    like($branch,qr/\$self->\{options\}->player if \$format eq 'video'/,'custom video setting retained');
    like($branch,qr/\$self->\{options\}->audio if \$format eq 'audio'/,'custom audio setting retained');
    like($branch,qr/\$result ne 'missing_file'/,'retry only for missing files');
    like($branch,qr/\$retry->destroy;\s*return if \$response ne 'yes'/,'cancel exits safely');
    like($branch,qr/\$dialog->destroy;\s*return;/,'refused paths cannot reach legacy branch');
    like($branch,qr/\$self->_afterExternalLaunch;\s*return 1;/,'success exits before legacy branch');
    unlike($branch,qr/\bsystem\s*\(|\bexec\s*\(/,'no direct shell on new route');
    unlike($launch,qr/system\s*\(\s*"start/,'old Windows start removed');
    like($launch,qr/\$format eq 'image'.*?GCImageDialog.*?return;/s,'internal image viewer retained');
};

done_testing;
