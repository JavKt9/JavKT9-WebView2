use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib/gcstar";
use File::Spec;
use File::Basename qw(basename dirname);
use Fcntl qw(O_WRONLY O_CREAT O_EXCL);
use JSON::PP ();
use GCJavUpdateUI;
use GCJavUpdateManager;

my $root = File::Spec->rel2abs(File::Spec->catdir($FindBin::Bin,'..','..'));
my $id = GCJavUpdateUI::identity($root);
die "Worker requires experimental installation\n" unless $id->{channel} eq 'experimental';
my $out = $ENV{JAVKT9_UPDATE_RESULT};
die "Invalid result destination\n" unless defined($out)
    && File::Spec->file_name_is_absolute($out)
    && basename($out) eq 'result.json'
    && basename(dirname($out)) =~ /\Ajavkt9-update-[A-Za-z0-9_]+\z/;
# Never replace an existing destination, even if launched with a bad value.
sysopen my $fh,$out,O_WRONLY|O_CREAT|O_EXCL,0600 or die "Cannot create result\n";
binmode $fh,':raw' or die "Cannot set result mode\n";
my $r = GCJavUpdateManager->check(%$id);
print {$fh} JSON::PP->new->utf8->canonical->encode($r) or die "Cannot write result\n";
close $fh or die "Cannot close result\n";
exit 0;
