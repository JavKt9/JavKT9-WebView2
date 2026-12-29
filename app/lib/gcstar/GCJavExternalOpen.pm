package GCJavExternalOpen;

use strict;
use warnings;
use Encode ();
use Socket ();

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

sub _default_browser {
    my ($url)=@_;
    # GIO is already initialized by GCMainWindow. Do not fall back to cmd,
    # explorer, start or a different protocol when the native API fails.
    return Glib::IO::AppInfo::launch_default_for_uri($url,undef);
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

1;
