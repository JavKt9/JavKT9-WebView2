use strict;
use warnings;
use FindBin;
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;

# Check the exact downloadFile routine with controlled responses; no network
# requests, browser profile, cookies or external service are accessed.
my $source=$ENV{JAVKT9_HTTPS_TEST_SOURCE}
    || "$FindBin::Bin/../app/lib/gcstar/GCUtils.pm";
open my $fh,'<:raw',$source or die "Cannot read GCUtils: $!";
my $code=do { local $/; <$fh> };
close $fh;
my ($method)=$code =~ /(^sub downloadFile\b.*?)(?=^use POSIX qw\/strftime\/;)/ms;
die "Cannot locate GCUtils::downloadFile" unless defined $method;

{
    package HTTPSFixtureResponse;
    sub code { $_[0]->{code} }
    sub content { $_[0]->{content} }
    sub header { $_[0]->{location} }
}
{
    package HTTP::Cookies::Netscape;
    sub new { bless {},shift }
}
{
    package HTTPSFixtureHeaders;
    sub referer { $_[0]->{referer}=$_[1] }
}
{
    package HTTPSFixtureOptions;
    sub proxy { $_[0]->{proxy} }
    sub cookieJar { '' }
}
{
    package LWP::UserAgent;
    our $last;
    our @planned;
    sub new {
        $last=bless {
            requests=>[], network=>[],
            ssl=>{
                verify_hostname=>defined($ENV{PERL_LWP_SSL_VERIFY_HOSTNAME})
                    ? $ENV{PERL_LWP_SSL_VERIFY_HOSTNAME} : 1,
                SSL_verify_mode=>1,
            },
        },shift;
        return $last;
    }
    sub proxy { $_[0]->{proxy}=$_[2] }
    sub cookie_jar {}
    sub agent { $_[0]->{agent}=$_[1] }
    sub ssl_opts {
        my ($self,%opts)=@_;
        $self->{ssl}{$_}=$opts{$_} for keys %opts;
    }
    sub protocols_allowed { $_[0]->{allowed}=$_[1] }
    sub default_headers { bless {},'HTTPSFixtureHeaders' }
    sub get {
        my ($self,$url)=@_;
        push @{$self->{requests}},$url;
        my ($scheme)=$url =~ /\A([^:]+):/;
        if ($self->{allowed} && !grep { lc($_) eq lc($scheme || '') } @{$self->{allowed}}) {
            return bless {code=>500,content=>'Blocked scheme'},'HTTPSFixtureResponse';
        }
        push @{$self->{network}},$url;
        die 'Unexpected additional request' unless @planned;
        return bless shift(@planned),'HTTPSFixtureResponse';
    }
}
{
    package GCUtils;
    sub localName { $_[0] }
    sub getSafeFileName { 'fixture' }
}
my $loaded=eval "package GCUtils;\n$method\n1;";
die $@ unless $loaded;

sub fixture {
    my $dir=tempdir(CLEANUP=>1);
    my $target=File::Spec->catfile($dir,'download.bin');
    my $settings={options=>bless({proxy=>'#none'},'HTTPSFixtureOptions'),agent=>'JavKT9 test'};
    return ($target,$settings);
}
sub read_raw {
    my ($file)=@_;
    open my $fh,'<:raw',$file or return undef;
    my $raw=do { local $/; <$fh> };
    close $fh;
    return $raw;
}
sub write_raw {
    my ($file,$raw)=@_;
    open my $fh,'>:raw',$file or die $!;
    print {$fh} $raw or die $!;
    close $fh or die $!;
}
sub run_download {
    my ($url,$target,$settings,@responses)=@_;
    local @LWP::UserAgent::planned=@responses;
    # The original routine prints failed response codes; silence fixture URLs.
    local *STDOUT;
    open STDOUT,'>',\my $ignored or die $!;
    GCUtils::downloadFile($url,$target,$settings);
    return $LWP::UserAgent::last;
}

local $ENV{GCS_DEBUG_PLUGIN_PHASE}=0;
subtest 'HTTPS uses peer and hostname verification' => sub {
    my ($target,$settings)=fixture();
    my $u='https://example.test/item';
    my $ua=run_download($u,$target,$settings,{code=>200,content=>'fixture'});
    is($ua->{ssl}{verify_hostname},1,'hostname verification explicitly enabled');
    is($ua->{ssl}{SSL_verify_mode},1,'certificate peer verification enabled');
    is_deeply($ua->{allowed},['https'],'HTTPS-only protocols');
    is_deeply($ua->{network},[$u],'single network request');
    is(read_raw($target),'fixture','valid response saved');
};
subtest 'invalid TLS response never overwrites an existing file' => sub {
    my ($target,$settings)=fixture();
    my $u='https://example.test/item';
    write_raw($target,'existing data');
    my $ua=run_download($u,$target,$settings,{code=>500,content=>'certificate verify failed'});
    is($ua->{ssl}{verify_hostname},1,'hostname verification retained');
    is_deeply($ua->{network},[$u],'no insecure fallback or retry');
    is(read_raw($target),'existing data','existing destination preserved');
};
subtest 'HTTPS redirect to HTTP is blocked for 301 and 302' => sub {
    for my $status (301,302) {
        my ($target,$settings)=fixture();
        my $u='HTTPS://example.test/item';
        my $downgrade='http://example.test/item';
        # The fallback response would be available only if the insecure
        # request were actually made, which must never happen.
        my $ua=run_download($u,$target,$settings,
            {code=>$status,location=>$downgrade},
            {code=>200,content=>'insecure'});
        is_deeply($ua->{network},[$u],'downgrade refused before a network request');
        ok(!-e $target,'insecure response not saved');
    }
};
subtest 'HTTPS redirect to another HTTPS URL remains supported' => sub {
    my ($target,$settings)=fixture();
    my $u='https://example.test/item';
    my $next='https://other.example.test/item';
    my $ua=run_download($u,$target,$settings,
        {code=>302,location=>$next},
        {code=>200,content=>'fixture'});
    is_deeply($ua->{network},[$u,$next],'secure redirect follows');
    is($ua->{ssl}{verify_hostname},1,'verification remains enabled');
    is(read_raw($target),'fixture','valid response saved');
};
subtest 'HTTPS redirect to non-web scheme is blocked' => sub {
    my ($target,$settings)=fixture();
    my $u='https://example.test/item';
    my $ua=run_download($u,$target,$settings,
        {code=>302,location=>'file:///test-fixture'},
        {code=>200,content=>'unexpected'});
    is_deeply($ua->{network},[$u],'non-HTTPS scheme refused');
    ok(!-e $target,'no response saved');
};
subtest 'legacy explicit HTTP links retain existing behavior' => sub {
    my ($target,$settings)=fixture();
    my $u='http://example.test/item';
    my $ua=run_download($u,$target,$settings,{code=>200,content=>'fixture'});
    is_deeply($ua->{network},[$u],'legacy HTTP still requested');
    is(read_raw($target),'fixture','legacy response saved');
    is($ua->{ssl}{verify_hostname},1,'any HTTPS connection still verifies its host');
};
subtest 'environment cannot disable hostname checks on this downloader' => sub {
    local $ENV{PERL_LWP_SSL_VERIFY_HOSTNAME}=0;
    my ($target,$settings)=fixture();
    my $ua=run_download('https://example.test/item',$target,$settings,
        {code=>200,content=>'fixture'});
    is($ua->{ssl}{verify_hostname},1,'explicit check overrides insecure default');
    is($ua->{ssl}{SSL_verify_mode},1,'peer verification remains enabled');
};
done_testing;
