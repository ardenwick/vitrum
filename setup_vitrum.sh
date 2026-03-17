mydir="$(realpath $(dirname $BASH_SOURCE))"

cd $mydir

function setup_git()
{
    local repr="export PATH=\"$mydir/bin/:\$PATH\""
    mkdir -p /etc/profile.d/
    echo "$repr" >> /etc/profile.d/vitrum-git.sh
}

setup_git

# ./www/setup_www.sh
