use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../app/lib/gcstar";
use Test::More;
use JSON::PP ();

# No external service is used. The fixture captures the exact HTTP client
# configuration and only returns responses supplied by the test.
{
    package UpdateFixtureResponse;
    sub code { $_[0]->{code} }
    sub content { $_[0]->{body} }
    sub header { $_[1] eq 'Client-Aborted' ? $_[0]->{aborted} : undef }
}
{
    package LWP::UserAgent;
    our (@planned,@clients,@requests);
    sub new {
        my ($class,%args)=@_;
        my $self = bless {options=>\%args,ssl=>{}},$class;
        push @clients,$self;
        return $self;
    }
    sub ssl_opts { my ($self,%opts)=@_; $self->{ssl}=\%opts }
    sub protocols_allowed { $_[0]->{protocols}=$_[1] }
    sub requests_redirectable { $_[0]->{redirectable}=$_[1] }
    sub get {
        my ($self,$url,@headers)=@_;
        push @requests,[$url,@headers];
        die 'unexpected request' unless @planned;
        my $response=shift @planned;
        die 'simulated transport failure' unless defined $response;
        return bless $response,'UpdateFixtureResponse';
    }
}
$INC{'LWP/UserAgent.pm'}=__FILE__;
require GCJavUpdateManager;

sub released {
    my ($tag,%overrides)=@_;
    return {
        code=>200,
        body=>JSON::PP->new->utf8->encode({
            tag_name=>$tag, draft=>JSON::PP::false,
            prerelease=>JSON::PP::false,%overrides,
        }),
    };
}
sub checked {
    my ($response,$version,$channel)=@_;
    @LWP::UserAgent::planned=($response);
    return GCJavUpdateManager->check(
        current_version=>$version,channel=>$channel//'github');
}
my $endpoint='https://api.github.com/repos/JavKt9/JavKT9-WebView2/releases/latest';

subtest 'fixed public endpoint and strict TLS with no redirects or credentials' => sub {
    local $ENV{PERL_LWP_SSL_VERIFY_HOSTNAME}=0;
    my $result=checked(released('v1.2.0'),'1.1.0');
    is($result->{status},'newer_release','new stable release detected');
    is($result->{latest_version},'1.2.0','latest version shown');
    is_deeply($LWP::UserAgent::requests[-1],[$endpoint,Accept=>'application/vnd.github+json'],
        'fixed endpoint, no authorization or cookies');
    my $client=$LWP::UserAgent::clients[-1];
    is_deeply($client->{ssl},{verify_hostname=>1,SSL_verify_mode=>1},'both TLS checks explicitly enabled');
    is_deeply($client->{protocols},['https'],'HTTPS only');
    is($client->{options}{max_redirect},0,'redirections disabled');
    is_deeply($client->{redirectable},[],'no method is redirectable');
    is($client->{options}{timeout},15,'bounded timeout');
    is($client->{options}{max_size},262144,'bounded body size');
};
subtest 'stable release comparison is numeric and prevents downgrades' => sub {
    for my $case (
        ['v0.9.10','0.9.9','newer_release'],
        ['v0.9.9','0.9.10','local_newer'],
        ['v0.9.9','0.9.9.1-rc.1','local_newer'],
        ['v0.9.9.1','0.9.9.1-rc.1','newer_release'],
        ['v0.9.9.1','0.9.9.1','same_version'],
        ['v0.9.9','0.9.9.0','same_version'],
    ) {
        my ($tag,$local,$expected)=@$case;
        is(checked(released($tag),$local)->{status},$expected,"$tag compared with $local");
    }
};
subtest 'experimental edition sees only a reference, never an update instruction' => sub {
    my $result=checked(released('v1.0.0'),'0.9.9.1-rc.1','experimental');
    is($result->{status},'reference_newer','new public release is reference only');
    is($result->{reference_only},1,'experimental flag set');
    is($result->{channel},'experimental','channel retained');
    ok(!exists($result->{download_url}),'no download target');
};
subtest 'Store and invalid local configuration do not contact GitHub' => sub {
    my $count=scalar @LWP::UserAgent::requests;
    is(GCJavUpdateManager->check(channel=>'store',current_version=>'1.0.999.0')->{status},
        'store_managed','Store uses own channel, not numeric package revision');
    is(GCJavUpdateManager->check(channel=>'unknown',current_version=>'1.0.0')->{status},
        'unsupported_channel','unknown channel fails closed');
    is(GCJavUpdateManager->check()->{status},'unsupported_channel','missing channel fails closed');
    for my $bad ('', '1.0.999.0-dev', '1.8.1.RC-db9844e3','0.09.9','1.9999999.0','v1.0.0',[]) {
        is(GCJavUpdateManager->check(channel=>'github',current_version=>$bad)->{status},
            'invalid_local_version','invalid version rejected');
    }
    is(scalar @LWP::UserAgent::requests,$count,'no network attempt');
};
subtest 'drafts and prereleases never become stable updates' => sub {
    for my $flag (qw(draft prerelease)) {
        my $result=checked(released('v9.9.9',$flag=>JSON::PP::true),'1.0.0');
        is($result->{status},'not_stable',"$flag rejected");
        ok(!exists($result->{release_url}),'no release link');
    }
};
subtest 'malformed metadata and non-release tags fail closed' => sub {
    for my $case (
        {code=>200,body=>'bad json'},
        {code=>200,body=>'[]'},
        released('v1.2.3',draft=>0),
        released('v1.2.3',prerelease=>'false'),
        released('v1.2.3',draft=>undef),
        released('v1.2.3-rc.1'),
        released('gcstar-cygwin-experimental-1'),
        released('v1.2.3/../../other'),
        released('v01.2.3'),
        released('v1.2.3.4.5'),
        released('v1.2.3' . ('9' x 90)),
    ) {
        my $result=checked($case,'1.0.0');
        is($result->{status},'invalid_response','invalid release rejected');
        ok(!exists($result->{release_url}),'no destination');
    }
};
subtest '404 is not up to date and other network errors do not produce updates' => sub {
    my $result=checked({code=>404,body=>'{}'},'1.0.0');
    is($result->{status},'stable_unavailable','no stable release or inaccessible repository');
    is($result->{http_code},404,'HTTP status recorded');
    for my $code (301,302,307,403,429,500) {
        my $before=scalar @LWP::UserAgent::requests;
        my $result=checked({code=>$code,body=>'{}'},'1.0.0');
        is($result->{status},'http_error',"HTTP $code not treated as update");
        is($result->{http_code},$code,'HTTP status retained');
        is(scalar @LWP::UserAgent::requests,$before+1,'no retries or redirects');
    }
    is(checked(undef,'1.0.0')->{status},'network_error','transport exception handled');
};
subtest 'oversize and truncated responses rejected' => sub {
    my $huge = released('v1.2.3',body=>'x' x 262144);
    is(checked($huge,'1.0.0')->{status},'invalid_response','over-limit body rejected');
    my $cut = released('v1.2.3');
    $cut->{aborted}='max_size';
    is(checked($cut,'1.0.0')->{status},'invalid_response','LWP truncated response rejected');
};
subtest 'untrusted URLs and assets are not exposed or acted upon' => sub {
    my $result=checked(released('v1.2.3',
        html_url=>'https://untrusted.invalid/',
        assets=>[{browser_download_url=>'https://untrusted.invalid/installer.exe'}],
        body=>'Untrusted release notes'),'1.0.0');
    is($result->{status},'newer_release','version detected only');
    is($result->{release_url},'https://github.com/JavKt9/JavKT9-WebView2/releases/tag/v1.2.3',
        'only locally constructed official release destination');
    ok(!exists($result->{download_url}) && !exists($result->{assets}) && !exists($result->{body}),
        'no remote downloads or content exposed');
};
done_testing;
