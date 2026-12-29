package GCJavExternalOpen;

use strict;
use warnings;
use Encode ();
use Socket ();
use File::Spec::Win32 ();
use MIME::Base64 ();

# The URL itself is data, never a command or a shell argument list.
# Accept absolute HTTP(S) URLs with a conventional host and port only.
# Preserve query strings/fragments and percent-encode non-ASCII path data.
sub web_url {
    my ($url) = @_;
    return undef unless defined($url) && !ref($url)
        && length($url) && length($url) <= 8192;
    return undef if $url =~ /[\x00-\x20\x7f\\<>"`{}|^]/ || $url =~ /\p{Cc}|\p{Cf}|\p{Z}/
        || $url =~ /%(?![0-9a-f]{2})/i
        || $url =~ /%(?:0[0-9a-f]|1[0-9a-f]|7f|5c)/i;
    return undef unless $url =~ m{\Ahttps?://([^/?#]+)(?:[/?#].*)?\z}i;
    my $authority = $1;
    my ($host,$port);
    if ($authority =~ /\A\[([0-9a-f:.]+)\](?::([0-9]{1,5}))?\z/i) {
        ($host,$port)=($1,$2);
        return undef unless eval { defined Socket::inet_pton(Socket::AF_INET6(),$host) };
    } elsif ($authority =~ /\A([a-z0-9.-]+)(?::([0-9]{1,5}))?\z/i) {
        ($host,$port)=($1,$2);
        return undef if length($host)>253;
        my $labels = $host;
        $labels =~ s/\.\z//;
        return undef unless length($labels);
        return undef if grep { !/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/i }
            split(/\./,$labels,-1);
    } else {
        # In particular: no userinfo, percent-encoded host or other scheme.
        return undef;
    }
    return undef if defined($port) && ($port < 1 || $port > 65535);
    $url =~ s/([^\x00-\x7f]+)/_encode_nonascii($1)/ge;
    return length($url)<=8192 ? $url : undef;
}

sub _encode_nonascii {
    my ($s)=@_;
    $s=Encode::encode('UTF-8',$s) if utf8::is_utf8($s);
    return join '',map {sprintf '%%%02X',$_} unpack('C*',$s);
}

# Browser preference is a single existing local executable, not a command
# line. Require a drive-rooted path, never PATH search, relative, UNC, scripts
# or shell commands; the catalog has no way to choose this executable.
sub browser_path {
    my ($path)=@_;
    return undef unless defined($path) && !ref($path)
        && $path =~ m{\A[A-Za-z]:[\\/][^\x00-\x1f\x7f"<>|?*:]+\.exe\z}i;
    return undef if $path =~ m{(?:^|[\\/])(?:\.{1,2}|[^\\/]*[ .])(?:[\\/]|\z)};
    return $path;
}

sub _native_browser_path {
    my ($path)=@_;
    require Encode::Locale;
    return Encode::encode('locale_fs',$path,Encode::FB_CROAK());
}

sub _is_file { return -f $_[0] }

# GIO's Windows launcher needs missing GSpawn helpers in our runtime.
# Use the OS-installed Windows PowerShell as a small native-launch adapter.
# The command is constant; the validated URI is a child environment value,
# never inserted into PowerShell source, command-line arguments or cmd.exe.
sub _powershell_path {
    require Win32;
    my $system=Win32::GetFolderPath(0x0025); # CSIDL_SYSTEM
    return undef unless defined($system) && length($system);
    my $exe=File::Spec::Win32->catfile(
        $system,'WindowsPowerShell','v1.0','powershell.exe');
    return undef unless browser_path($exe);
    $exe=_native_browser_path($exe);
    return _is_file($exe) ? $exe : undef;
}

sub _run_powershell {
    my ($exe,@args)=@_;
    # Indirect-object system avoids the Windows shell fallback.
    return system { $exe } $exe,@args;
}

sub _default_browser {
    my ($url)=@_;
    my $exe=_powershell_path();
    return 0 unless defined $exe;
    local $ENV{JAVKT9_OPEN_WEB_URI}=$url;
    my $script=q{$ErrorActionPreference = 'Stop'; try { $uri = [Uri]$env:JAVKT9_OPEN_WEB_URI; if (-not $uri.IsAbsoluteUri -or ($uri.Scheme -ne 'http' -and $uri.Scheme -ne 'https') -or $uri.UserInfo -or -not $uri.Host) { exit 2 }; $info = New-Object System.Diagnostics.ProcessStartInfo; $info.FileName = $env:JAVKT9_OPEN_WEB_URI; $info.Arguments = ''; $info.UseShellExecute = $true; $info.Verb = 'open'; [void][System.Diagnostics.Process]::Start($info); exit 0 } catch { exit 1 }};
    my $rc=_run_powershell($exe,'-NoLogo','-NoProfile','-NonInteractive',
        '-WindowStyle','Hidden','-Command',$script);
    return defined($rc) && $rc == 0;
}

sub _spawn_browser {
    my ($exe,$url)=@_;
    require Win32;
    # Win32::Spawn takes an explicit executable and a Windows argument
    # string. All quotes and backslashes are excluded from the URL;
    # the executable was separately validated. No command interpreter.
    my $pid=0;
    return Win32::Spawn($exe,'"'.$exe.'" "'.$url.'"',$pid) && $pid>0;
}

sub open_web {
    my ($url,$browser)=@_;
    $url=web_url($url);
    return 'invalid_url' unless defined $url;
    if (defined($browser) && (ref($browser) || length($browser))) {
        my $exe=browser_path($browser);
        return 'invalid_browser' unless defined $exe;
        $exe=eval { _native_browser_path($exe) };
        return 'invalid_browser' unless defined($exe) && _is_file($exe);
        return eval { _spawn_browser($exe,$url) } ? 'opened' : 'open_failed';
    }
    return eval { _default_browser($url) } ? 'opened' : 'open_failed';
}

# An external media field is not an executable or a generic ShellExecute
# target. Only conventional media/document extensions are accepted for the
# corresponding format. Disc images, playlists, scripts, links and active
# document formats are deliberately not in this list.
my %media_extensions = (
    video => {map {$_=>1} qw(3gp 3g2 asf avi flv m1v m2v m4v mkv mov mp4 mpeg mpg mpe mxf nsv ogg ogv rm rmvb ts m2ts mts webm wmv vob)},
    audio => {map {$_=>1} qw(aac ac3 aif aiff alac amr ape au flac m4a m4b mp2 mp3 ogg oga opus wav wma mka)},
    ebook => {map {$_=>1} qw(txt pdf epub azw azw3 mobi fb2 djvu cbr cbz lit pdb lrf lrx)},
);

sub _absolute_local_path {
    my ($path)=@_;
    return undef unless defined($path) && !ref($path) && length($path)<=4096;
    # No drive-relative, UNC, device, NT namespace or file URI paths.
    return undef unless $path =~ m{\A([A-Za-z]):[\\/](.+)\z};
    my ($drive,$rest)=($1,$2);
    my @parts=split m{[\\/]},$rest,-1;
    return undef unless @parts;
    for my $part (@parts) {
        return undef if $part eq '' || $part eq '.' || $part eq '..'
            || $part =~ /[\x00-\x1f\x7f"<>|?*:]/ || $part =~ /\p{Cc}|\p{Cf}/
            || $part =~ /[ .]\z/;
        # DOS devices remain reserved even when followed by an extension.
        return undef if $part =~ /\A(?:con|prn|aux|nul|conin\$|conout\$|com[1-9\x{b9}\x{b2}\x{b3}]|lpt[1-9\x{b9}\x{b2}\x{b3}])(?:[ ]*\.|\z)/i;
    }
    return $drive.':\\'.join('\\',@parts);
}

sub media_path {
    my ($path,$format)=@_;
    return undef unless defined($format) && !ref($format) && exists $media_extensions{$format};
    $path=_absolute_local_path($path);
    return undef unless defined($path) && $path =~ /\.([a-z0-9]+)\z/i;
    return $media_extensions{$format}->{lc($1)} ? $path : undef;
}

sub _player_path {
    my ($path)=@_;
    $path=_absolute_local_path($path);
    return defined($path) && $path =~ /\.exe\z/i ? $path : undef;
}

sub _utf8_b64 {
    my ($text)=@_;
    return MIME::Base64::encode_base64(
        Encode::encode('UTF-8',$text,Encode::FB_CROAK()),'');
}

sub _open_local_media {
    my ($file,$player)=@_;
    my $exe=_powershell_path();
    return 'open_failed' unless defined $exe;
    # Encode Unicode paths as ASCII for the child environment. No path is
    # inserted into PowerShell source or a command string.
    local $ENV{JAVKT9_OPEN_MEDIA_FILE}=_utf8_b64($file);
    local $ENV{JAVKT9_OPEN_MEDIA_PLAYER}=defined($player) ? _utf8_b64($player) : '';
    my $script=q{$ErrorActionPreference = 'Stop'; try { $file = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$env:JAVKT9_OPEN_MEDIA_FILE)); $player = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$env:JAVKT9_OPEN_MEDIA_PLAYER)); if ([IO.Path]::GetFullPath($file) -ne $file) { exit 2 }; try { $attrs = [IO.File]::GetAttributes($file) } catch { exit 3 }; if (($attrs -band [IO.FileAttributes]::ReparsePoint) -or ($attrs -band [IO.FileAttributes]::Directory) -or ($attrs -band [IO.FileAttributes]::Device)) { exit 2 }; if (-not [IO.File]::Exists($file)) { exit 3 }; $stream = [IO.File]::Open($file,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite); try { $a = $stream.ReadByte(); $b = $stream.ReadByte() } finally { $stream.Dispose() }; if ($a -lt 0 -or $b -lt 0 -or ($a -eq 77 -and $b -eq 90)) { exit 2 }; $info = New-Object System.Diagnostics.ProcessStartInfo; if ($player) { if ([IO.Path]::GetFullPath($player) -ne $player -or [IO.Path]::GetExtension($player) -ne '.exe' -or -not [IO.File]::Exists($player)) { exit 4 }; $pa = [IO.File]::GetAttributes($player); if (($pa -band [IO.FileAttributes]::ReparsePoint) -or ($pa -band [IO.FileAttributes]::Directory)) { exit 4 }; $info.FileName = $player; $info.Arguments = [string][char]34 + $file + [char]34; $info.UseShellExecute = $false } else { $info.FileName = $file; $info.Arguments = ''; $info.UseShellExecute = $true; $info.Verb = 'open' }; [void][System.Diagnostics.Process]::Start($info); exit 0 } catch { exit 1 }};
    my $rc=_run_powershell($exe,'-NoLogo','-NoProfile','-NonInteractive',
        '-WindowStyle','Hidden','-Command',$script);
    return 'open_failed' unless defined($rc) && $rc>=0 && !($rc & 127);
    my %status=(0=>'opened',2=>'invalid_file',3=>'missing_file',4=>'invalid_player');
    return $status{$rc >> 8} || 'open_failed';
}

sub open_media {
    my ($file,$format,$player)=@_;
    return 'unsupported_format' unless defined($format) && !ref($format)
        && exists $media_extensions{$format};
    # Existing streaming HTTP(S) links keep their original behavior: the
    # default web association or an explicitly configured local player.
    # No FTP or other protocol can reach the legacy launcher.
    if (defined($file) && !ref($file) && $file =~ m{\Ahttps?://}i) {
        my $result=open_web($file,$player);
        return $result eq 'invalid_browser' ? 'invalid_player' : $result;
    }
    $file=media_path($file,$format);
    return 'invalid_file' unless defined $file;
    if (defined($player) && (ref($player) || length($player))) {
        $player=_player_path($player);
        return 'invalid_player' unless defined $player;
    } else {
        $player=undef;
    }
    return eval { _open_local_media($file,$player) } || 'open_failed';
}


1;
