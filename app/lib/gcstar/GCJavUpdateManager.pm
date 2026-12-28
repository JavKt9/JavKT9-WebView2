package GCJavUpdateManager;

use strict;
use warnings;
use JSON::PP ();

# Read-only release discovery. The channel and application version must
# come from the local caller, never from a collection or a server response.
# This component intentionally has no downloads, installers, UI or timers.

my $REPOSITORY = 'https://github.com/JavKt9/JavKT9-WebView2';
my $ENDPOINT = 'https://api.github.com/repos/JavKt9/JavKT9-WebView2/releases/latest';
my $MAX_BYTES = 256 * 1024;

sub _version {
    my ($value) = @_;
    return unless defined $value && !ref $value && length($value) <= 64;
    my ($a,$b,$c,$d,$rc) = $value =~ /\A(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})(?:\.(0|[1-9][0-9]{0,5}))?(?:-rc\.([1-9][0-9]{0,5}))?\z/;
    return unless defined $a;
    return [$a+0,$b+0,$c+0,defined($d) ? $d+0 : 0,defined($rc) ? 0 : 1,defined($rc) ? $rc+0 : 0];
}

sub _compare {
    my ($a,$b) = @_;
    for my $i (0..$#$a) {
        my $cmp = $a->[$i] <=> $b->[$i];
        return $cmp if $cmp;
    }
    return 0;
}

sub _request {
    require LWP::UserAgent;
    my $browser = LWP::UserAgent->new(
        timeout => 15,
        max_size => $MAX_BYTES,
        max_redirect => 0,
        agent => 'JavKT9-UpdateManager/1',
    );
    $browser->ssl_opts(verify_hostname => 1, SSL_verify_mode => 1);
    $browser->protocols_allowed(['https']);
    $browser->requests_redirectable([]);
    return $browser->get($ENDPOINT, Accept => 'application/vnd.github+json');
}

sub check {
    my ($class, %args) = @_;
    my $channel = $args{channel};
    return {status => 'unsupported_channel'}
        unless defined($channel) && !ref($channel)
            && $channel =~ /\A(?:github|experimental|store)\z/;

    # A packaged Store edition must use its own distribution channel.
    # No GitHub request or package version comparison is made for it.
    return {status => 'store_managed', channel => 'store'}
        if $channel eq 'store';

    my $current = _version($args{current_version});
    return {status => 'invalid_local_version', channel => $channel}
        unless $current;

    my %base = (
        channel => $channel,
        current_version => $args{current_version},
        reference_only => $channel eq 'experimental' ? 1 : 0,
    );
    my $response = eval { _request() };
    return {%base, status => 'network_error'} unless $response;

    my ($code,$raw,$aborted);
    my $ok = eval {
        $code = $response->code;
        $aborted = $response->header('Client-Aborted');
        $raw = $response->content if $code == 200 && !defined($aborted);
        1;
    };
    return {%base, status => 'network_error'} unless $ok && defined($code);
    # 404 can also mean the repository is inaccessible. Never interpret it
    # as a successful up-to-date check or a reason to use a different URL.
    return {%base, status => 'stable_unavailable', http_code => 404}
        if $code == 404;
    return {%base, status => 'http_error', http_code => $code}
        unless $code == 200;
    return {%base, status => 'invalid_response'}
        if defined($aborted) || !defined($raw) || length($raw) > $MAX_BYTES;

    my $release = eval { JSON::PP->new->utf8->decode($raw) };
    return {%base, status => 'invalid_response'} unless ref($release) eq 'HASH';
    for my $flag (qw(draft prerelease)) {
        return {%base, status => 'invalid_response'}
            unless JSON::PP::is_bool($release->{$flag});
        return {%base, status => 'not_stable'} if $release->{$flag};
    }
    my $tag = $release->{tag_name};
    return {%base, status => 'invalid_response'}
        unless defined($tag) && !ref($tag) && $tag =~ /\Av([0-9.]+)\z/;
    my $latest_string = $1;
    my $latest = _version($latest_string);
    return {%base, status => 'invalid_response'} unless $latest;
    my $cmp = _compare($latest,$current);

    # Ignore all server-provided URLs, release text and asset URLs. The
    # only offered destination is our own release page for the safe tag.
    # A newer published release is not a claim of a signed installer.
    return {
        %base,
        latest_version => $latest_string,
        release_url => "$REPOSITORY/releases/tag/$tag",
        status => $cmp > 0
            ? ($channel eq 'experimental' ? 'reference_newer' : 'newer_release')
            : ($cmp == 0 ? 'same_version' : 'local_newer'),
    };
}

1;
