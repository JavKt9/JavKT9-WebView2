package GCUpdater;

###################################################
#
#  Copyright 2005 Tian
#
#  This file is part of GCstar.
#
#  GCstar is free software; you can redistribute it and/or modify
#  it under the terms of the GNU General Public License as published by
#  the Free Software Foundation; either version 2 of the License, or
#  (at your option) any later version.
#
#  GCstar is distributed in the hope that it will be useful,
#  but WITHOUT ANY WARRANTY; without even the implied warranty of
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#  GNU General Public License for more details.
#
#  You should have received a copy of the GNU General Public License
#  along with GCstar; if not, write to the Free Software
#  Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301, USA
#
###################################################

use strict;
use warnings;

# JavKT9 is distributed independently from GCstar. The upstream updater
# must never download or replace application components. Keep the legacy
# package names as a fail-closed compatibility guard for old callers.

sub _disabled
{
    die "The legacy GCstar updater is disabled in JavKT9. Use official JavKT9 releases.\n";
}

{
    package GCRealUpdater;

    sub new           { GCUpdater::_disabled() }
    sub abort         { GCUpdater::_disabled() }
    sub getNextFile   { GCUpdater::_disabled() }
    sub createBrowser { GCUpdater::_disabled() }
    sub checkFile     { GCUpdater::_disabled() }
    sub updateNext    { GCUpdater::_disabled() }
    sub getIndex      { GCUpdater::_disabled() }
    sub total         { GCUpdater::_disabled() }
}

{
    package GCTextUpdater;

    sub new    { GCUpdater::_disabled() }
    sub update { GCUpdater::_disabled() }
}

1;
