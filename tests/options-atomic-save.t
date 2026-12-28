use strict;
use warnings;
use FindBin;
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use File::Path qw(make_path);

# Exercise the actual GCOptionLoader save routine without loading GTK.
my $source = $ENV{JAVKT9_OPTIONS_TEST_SOURCE}
    || "$FindBin::Bin/../app/lib/gcstar/GCOptions.pm";
open my $in, '<:raw', $source or die "Cannot read GCOptions: $!";
my $code = do { local $/; <$in> };
close $in;
my ($method) = $code =~ /(^    sub save\b.*?)(?=^    sub exists\b)/ms;
die "Cannot locate GCOptionLoader save" unless defined $method;
{
    package GCOptionLoader;
    use IO::File;
    use File::Basename qw(dirname);
    use File::Temp qw(tempfile);
    sub error { push @{$_[0]->{errors}}, [$_[1],$_[2]] }
}
my $loaded=eval "package GCOptionLoader;\n$method\n1;";
die $@ unless $loaded;

{
    package InterruptedOptionValue;
    use overload '""' => sub { die 'simulated interrupted serialization' },
        fallback => 1;
}
{
    package DestinationAppears;
    use overload '""' => sub {
        File::Path::make_path($_[0]->{path});
        return 'value';
    }, fallback => 1;
}
sub fixture {
    my $dir = tempdir(CLEANUP=>1);
    my $folder = File::Spec->catdir($dir,'profile with spaces');
    make_path($folder);
    my $file = File::Spec->catfile($folder,'GCstar.conf');
    return (bless({file=>$file, options=>{}, errors=>[]},'GCOptionLoader'),$file,$folder);
}
sub write_raw {
    my ($file,$value)=@_;
    open my $fh,'>:raw',$file or die $!;
    print {$fh} $value or die $!;
    close $fh or die $!;
}
sub read_raw {
    my ($file)=@_;
    open my $fh,'<:raw',$file or return undef;
    my $raw=do { local $/; <$fh> };
    close $fh;
    return defined($raw) ? $raw : '';
}
sub read_options {
    my ($file)=@_;
    open my $fh,'<:utf8',$file or die $!;
    my %values;
    while (my $line=<$fh>) {
        $line =~ s/\s$//;
        $values{$1}=$2 if $line =~ m{^(.*?)=(.*)$};
    }
    close $fh;
    return \%values;
}
sub temporary_files {
    my ($dir)=@_;
    opendir my $dh,$dir or die $!;
    my @files=grep { /^gcstar-options-.*\.tmp$/ } readdir($dh);
    closedir $dh;
    return scalar @files;
}
subtest 'new file preserves key=value format and Unicode' => sub {
    my ($o,$file,$dir)=fixture();
    $o->{options}={lang=>'ES',view=>2,theme=>'Sample '.chr(233),url=>'a=b=c',empty=>''};
    ok($o->save,'save succeeded');
    is_deeply(read_options($file),$o->{options},'exact values and encoding preserved');
    is(scalar(@{$o->{errors}}),0,'no diagnostic');
    is(temporary_files($dir),0,'no temporary files remain');
};
subtest 'existing preferences can be replaced repeatedly' => sub {
    my ($o,$file,$dir)=fixture();
    write_raw($file,"lang=EN\nview=0\n");
    $o->{options}={lang=>'ES',view=>3};
    ok($o->save,'existing file updated');
    is_deeply(read_options($file),{lang=>'ES',view=>3},'first update valid');
    $o->{options}={lang=>'FR',view=>1};
    ok($o->save,'second update succeeded');
    is_deeply(read_options($file),{lang=>'FR',view=>1},'second update valid');
    is(temporary_files($dir),0,'no temporary files remain');
};
subtest 'inline collection preferences without file remain unchanged' => sub {
    my $o=bless {options=>{view=>2},errors=>[]},'GCOptionLoader';
    is($o->save,undef,'no file to save');
    is_deeply($o->{options},{view=>2},'in-memory configuration intact');
    is_deeply($o->{errors},[],'no error');
};
subtest 'interruption while serializing preserves existing preferences' => sub {
    my ($o,$file,$dir)=fixture();
    my $previous="lang=EN\nview=3\n";
    write_raw($file,$previous);
    $o->{options}={a_first=>'new value',z_failure=>bless({},'InterruptedOptionValue')};
    my $result=eval { $o->save };
    my $exception=$@;
    ok(!$result,'save did not report success');
    is($exception,'','failure reported via normal preferences error callback');
    is(read_raw($file),$previous,'original bytes not truncated or overwritten');
    is(scalar(@{$o->{errors}}),1,'one diagnostic');
    like($o->{errors}[0][1]||'',qr/simulated interrupted serialization/,'error reason retained');
    is(temporary_files($dir),0,'incomplete temporary file removed');
    $o->{options}={lang=>'ES',view=>1};
    ok($o->save,'retry succeeds');
    is_deeply(read_options($file),{lang=>'ES',view=>1},'retry writes full configuration');
};
subtest 'interruption on first save leaves no partial preferences file' => sub {
    my ($o,$file,$dir)=fixture();
    $o->{options}={a_first=>'value',z_failure=>bless({},'InterruptedOptionValue')};
    my $result=eval { $o->save };
    ok(!$result,'first save failed');
    ok(!-e $file,'no partial primary file created');
    is(temporary_files($dir),0,'incomplete temporary file removed');
    is(scalar(@{$o->{errors}}),1,'failure reported');
};
subtest 'unexpected directory at destination is never replaced' => sub {
    my ($o,$file,$dir)=fixture();
    make_path($file);
    $o->{options}={view=>1};
    my $result=eval { $o->save };
    ok(!$result,'invalid destination rejected');
    ok(-d $file,'existing directory preserved');
    is(temporary_files($dir),0,'no temporary files remain');
    is(scalar(@{$o->{errors}}),1,'failure reported');
};
subtest 'missing parent directory reports failure instead of creating data' => sub {
    my ($o,$file,$dir)=fixture();
    $o->{file}=File::Spec->catfile($dir,'missing','GCstar.conf');
    $o->{options}={view=>1};
    my $result=eval { $o->save };
    ok(!$result,'save rejected');
    ok(!-e $o->{file},'no file created');
    is(scalar(@{$o->{errors}}),1,'failure reported');
};
subtest 'empty or undefined preferences preserve legacy serialization' => sub {
    my ($o,$file,$dir)=fixture();
    $o->{options}={present=>undef,''=>'ignored','0'=>'ignored'};
    ok($o->save,'save succeeded');
    is_deeply(read_options($file),{present=>''},'legacy empty values preserved');
    $o->{options}={};
    ok($o->save,'empty option set saved');
    is(read_raw($file),'','empty set represented as empty file');
    is(temporary_files($dir),0,'no temporary files remain');
};
subtest 'failed final rename preserves unexpected target and removes temporary' => sub {
    my ($o,$file,$dir)=fixture();
    $o->{options}={value=>bless({path=>$file},'DestinationAppears')};
    my $result=eval { $o->save };
    ok(!$result,'failed replacement reported');
    ok(-d $file,'directory created during save was not overwritten');
    is(temporary_files($dir),0,'temporary file removed after rename failure');
    is(scalar(@{$o->{errors}}),1,'failure reported');
    like($o->{errors}[0][1]||'',qr/Cannot replace preferences/,'rename error retained');
};
done_testing;
