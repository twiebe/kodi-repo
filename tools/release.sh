#!/bin/sh
# Build the add-ons from the release branch of their forks, the skins from the
# main branch of the skin repository, the font add-ons from the main branch
# of the font repository, Jellybear and the Home Assistant Remote from their main branch, add them to the repository, then
# commit and tag each released add-on in its source repository (annotated, with
# what changed). Pushing the commit and the tags is left to you.
#
#   tools/release.sh [jellyfin] [jellycon] [nightcity] [confuse] [tmdbhelper] [pkc] [pkcmovies] [pkctvshows]
#                    [fonts] [jellybear] [haremote]                                   (default: all)
#
# Each name builds only that add-on: nightcity and confuse share a source but are
# released on their own. Without a name confuse is part of all as soon as the branch
# of the skin has skins/confuse, and fonts as soon as the font repository is there.
# fonts builds the three font add-ons of Nightcity (resource.font.nightcity.jp, .sc
# and .tc), which share their source and version.
#
# The sources are expected next to this repository, override with
# JELLYFIN_KODI=/path, JELLYCON=/path, NIGHTCITY=/path, TMDBHELPER=/path, PKC=/path,
# PKC_MOVIES=/path, PKC_TVSHOWS=/path, FONTS=/path, JELLYBEAR=/path and HAREMOTE=/path.
# BRANCH picks another branch of the forks, NIGHTCITY_BRANCH another one of
# the skin, FONTS_BRANCH another one of the fonts, JELLYBEAR_BRANCH another one of Jellybear,
# HAREMOTE_BRANCH another one of the Home Assistant Remote.
# TMDb Helper and the fonts keep no news of their own: their tag notes are written by hand, in a
# file named by NOTES_TMDBHELPER or NOTES_FONTS (one "- " line each, like a skin's news). Without
# it the release stops before building and prints a draft from the commits to start from.
# Needs git, tar and Docker; the Python part runs in a container.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
JELLYFIN_KODI=${JELLYFIN_KODI:-$ROOT/../jellyfin-kodi}
JELLYCON=${JELLYCON:-$ROOT/../jellycon}
NIGHTCITY=${NIGHTCITY:-$ROOT/../kodi-skin-nightcity}
TMDBHELPER=${TMDBHELPER:-$ROOT/../plugin-video-themoviedb-helper}
PKC=${PKC:-$ROOT/../plexkodiconnect}
PKC_MOVIES=${PKC_MOVIES:-$ROOT/../plugin-video-plexkodiconnect-movies}
PKC_TVSHOWS=${PKC_TVSHOWS:-$ROOT/../plugin-video-plexkodiconnect-tvshows}
FONTS=${FONTS:-$ROOT/../kodi-font-nightcity}
JELLYBEAR=${JELLYBEAR:-$ROOT/../jellybear}
HAREMOTE=${HAREMOTE:-$ROOT/../kodi-ha-remote}
BRANCH=${BRANCH:-release}
NIGHTCITY_BRANCH=${NIGHTCITY_BRANCH:-main}
FONTS_BRANCH=${FONTS_BRANCH:-main}
JELLYBEAR_BRANCH=${JELLYBEAR_BRANCH:-main}
HAREMOTE_BRANCH=${HAREMOTE_BRANCH:-main}
IMAGE=kodi-repo-build
# Not .build or venv: the build.py of the add-ons skip folders with these names
BUILD=$ROOT/_release
# TMDb Helper has no build script, its zip is the branch without these
TMDBHELPER_EXCLUDE=".github .gitignore AGENTS.md AI_USAGE.md CONTRIBUTING.md icon.xcf"
# Neither has PlexKodiConnect and its helper add-ons (tests go by .gitattributes)
PKC_EXCLUDE=".DS_Store .codacy.yaml .gitattributes .github .gitignore CONTRIBUTING.md"
PKC_HELPER_EXCLUDE=".gitignore"

CONFUSE_ADDON=skins/confuse/addon.xml
if [ $# -eq 0 ]; then
    set -- jellyfin jellycon nightcity tmdbhelper pkc pkcmovies pkctvshows jellybear haremote
    if git -C "$NIGHTCITY" cat-file -e "$NIGHTCITY_BRANCH:$CONFUSE_ADDON" 2>/dev/null; then
        set -- "$@" confuse
    fi
    if git -C "$FONTS" rev-parse --verify --quiet "$FONTS_BRANCH^{commit}" >/dev/null 2>&1; then
        set -- "$@" fonts
    fi
fi

if [ -n "$(git -C "$ROOT" status --porcelain)" ]; then
    echo "kodi-repo has uncommitted changes, commit or stash them first" >&2
    exit 1
fi

rm -rf "$BUILD"
mkdir -p "$BUILD/out"

# The file of hand-written notes for an add-on, from NOTES_<NAME>
notes_file() { # name
    eval "printf '%s' \"\${NOTES_$(echo "$1" | tr a-z A-Z):-}\""
}

# A draft of the notes from the commits, for the add-ons without news of their own: for the fonts
# the subjects since the region's previous release tag, without their type; for TMDb Helper the
# subjects of the fork's own commits (without upstream's, from upstream/nexus, and the release
# commits) that its previous release did not have, the upstream version when it moved on, and
# what the previous release had and this one drops. The release branch is rebuilt on every new
# upstream version, so the previous release tag is found by name, not in the branch's history.
draft() { # name source commit [tag prefix]
    src=$2
    if [ "$1" = fonts ]; then
        before=$(git -C "$src" describe --tags --match "$4v*" --abbrev=0 "$3^" 2>/dev/null || true)
        git -C "$src" log --no-merges --reverse --format=%s "$3" ${before:+--not "$before"} |
            sed 's/^[a-z]*\(([^)]*)\)\{0,1\}!\{0,1\}: //' | sed 's/^/- /'
        return
    fi
    own() { # commit: the fork's own commit subjects up to it
        # upstream does not tag every release (6.21.1 to 6.21.3 were not): where the fork leaves
        # upstream's branch, else its last tag
        base=$(git -C "$src" merge-base "$1" upstream/nexus 2>/dev/null ||
            git -C "$src" describe --tags --match 'v*' --exclude 'v*-*' --abbrev=0 "$1")
        git -C "$src" log --no-merges --reverse --format=%s "$1" --not "$base" |
            sed 's/^:[a-z0-9_+-]*: //' | grep -v '^Release fork version' | grep -v '^version bump$' || true
    }
    upstream() { # commit: the upstream version it is built on
        git -C "$src" describe --tags --match 'v*' --exclude 'v*-*' --abbrev=0 "$1" 2>/dev/null | sed 's/^v//'
    }
    before=$(git -C "$src" tag -l 'v*-*' --sort=-version:refname --no-contains "$3" | head -1)
    own "$3" >"$BUILD/draft.now"
    if [ -z "$before" ]; then
        sed 's/^/- /' "$BUILD/draft.now"
        return
    fi
    own "$before" >"$BUILD/draft.before"
    [ "$(upstream "$3")" = "$(upstream "$before")" ] || echo "- Update to upstream $(upstream "$3")"
    grep -vxF -f "$BUILD/draft.before" "$BUILD/draft.now" | sed 's/^/- /' || true
    grep -vxF -f "$BUILD/draft.now" "$BUILD/draft.before" | sed 's/^/- Dropped: /' || true
}

for name in "$@"; do
    case $name in
        jellyfin) source=$JELLYFIN_KODI branch=$BRANCH ;;
        jellycon) source=$JELLYCON branch=$BRANCH ;;
        nightcity|confuse) source=$NIGHTCITY branch=$NIGHTCITY_BRANCH ;;
        tmdbhelper) source=$TMDBHELPER branch=$BRANCH id=plugin.video.themoviedb.helper exclude=$TMDBHELPER_EXCLUDE ;;
        pkc) source=$PKC branch=$BRANCH id=plugin.video.plexkodiconnect exclude=$PKC_EXCLUDE ;;
        pkcmovies) source=$PKC_MOVIES branch=$BRANCH id=plugin.video.plexkodiconnect.movies exclude=$PKC_HELPER_EXCLUDE ;;
        pkctvshows) source=$PKC_TVSHOWS branch=$BRANCH id=plugin.video.plexkodiconnect.tvshows exclude=$PKC_HELPER_EXCLUDE ;;
        fonts) source=$FONTS branch=$FONTS_BRANCH ;;
        jellybear) source=$JELLYBEAR branch=$JELLYBEAR_BRANCH ;;
        haremote) source=$HAREMOTE branch=$HAREMOTE_BRANCH ;;
        *) echo "unknown add-on: $name (jellyfin, jellycon, nightcity, confuse, tmdbhelper, pkc, pkcmovies, pkctvshows, fonts, jellybear or haremote)" >&2; exit 1 ;;
    esac
    commit=$(git -C "$source" rev-parse --verify --quiet "$branch^{commit}") || {
        echo "$source: no branch $branch" >&2
        exit 1
    }
    if [ "$name" = confuse ] && ! git -C "$source" cat-file -e "$commit:$CONFUSE_ADDON" 2>/dev/null; then
        echo "$source: branch $branch has no $CONFUSE_ADDON" >&2
        exit 1
    fi
    # The README links the source, so the release should be on GitHub too
    if [ "$(git -C "$source" rev-parse --verify --quiet "origin/$branch" || true)" != "$commit" ]; then
        echo "warning: $name $branch differs from origin/$branch (as of the last fetch), push it" >&2
    fi
    echo "$name: $branch at $(git -C "$source" log -1 --format='%h %s' "$commit")"
    case $name in tmdbhelper|fonts)
        file=$(notes_file "$name")
        if [ -z "$file" ] || [ ! -s "$file" ]; then
            prefix=
            [ "$name" != fonts ] || prefix=jp-
            echo "$name: write its release notes and pass them as NOTES_$(echo "$name" | tr a-z A-Z)=FILE; a draft from the commits:" >&2
            draft "$name" "$source" "$commit" "$prefix" | sed 's/^/    /' >&2
            exit 1
        fi ;;
    esac
    echo "$name $source $commit" >>"$BUILD/sources"
    case $name in tmdbhelper|pkc|pkcmovies|pkctvshows)
        # no build script: zipped as it is, straight into out/ (no folder of its own, so the
        # build below skips it)
        git -C "$source" archive --format=zip --prefix="$id/" -o "$BUILD/out/$id.zip" "$commit" -- . \
            $(for path in $exclude; do echo ":(exclude)$path"; done)
        continue ;;
    esac
    mkdir "$BUILD/$name"
    git -C "$source" archive "$commit" | tar -x -C "$BUILD/$name"
    # the fonts the build starts from: its download cache, if the source has one (the build
    # checks each file against its pinned checksum and downloads what is missing)
    if [ "$name" = fonts ] && [ -d "$source/_build/sources" ]; then
        mkdir -p "$BUILD/fonts/_build"
        cp -R "$source/_build/sources" "$BUILD/fonts/_build/"
    fi
done

# The build runs as the user, so its files are the user's. Rootless Podman (also behind a docker
# command) maps the user to root in the container: keep-id keeps the ids instead, and :z lets
# the container read the checkout under SELinux.
if docker --version 2>/dev/null | grep -qi podman; then
    run_as="--userns=keep-id" mount=":z"
else
    run_as="--user $(id -u):$(id -g)" mount=""
fi
docker build -q -t "$IMAGE" "$ROOT/tools" >/dev/null
docker run --rm $run_as -v "$ROOT:/repo$mount" -w /repo "$IMAGE" sh -ec '
    ls -d _release/*/ >/dev/null 2>&1 || { echo "the container cannot read _release in /repo" >&2; exit 1; }
    for dir in _release/*/; do
        [ "$dir" = _release/out/ ] && continue
        if [ -f "$dir/build.py" ]; then
            python "$dir/build.py" --version py3 --source "$dir" --target _release/out >/dev/null
        elif [ "$dir" = _release/confuse/ ]; then
            # the overlay of the skin: tools/build.py --skin NAME OUT_DIR
            python "$dir/tools/build.py" --skin confuse _release/out >/dev/null
        elif [ "$dir" = _release/jellybear/ ] || [ "$dir" = _release/haremote/ ]; then
            # Jellybear and the Home Assistant Remote: tools/build_zip.py --out OUT_DIR
            python "$dir/tools/build_zip.py" --out _release/out >/dev/null
        elif [ "$dir" = _release/fonts/ ]; then
            # the font add-ons, one per region: tools/build.py OUT_DIR (takes a while)
            python "$dir/tools/build.py" _release/out >/dev/null
        else
            # the skin: tools/build.py OUT_DIR
            python "$dir/tools/build.py" _release/out >/dev/null
        fi
    done
    python tools/build_repo.py _release/out/*.zip >_release/result.txt || status=$?
    cat _release/result.txt
    exit "${status:-0}"
'

added=$(sed -n 's/^added //p' "$BUILD/result.txt")
sources=$(cat "$BUILD/sources")
rm -rf "$BUILD"
if [ -z "$added" ]; then
    echo "Nothing to release: raise the version first (release.yaml of a Jellyfin fork, addon.xml of the others)."
    exit 0
fi

git -C "$ROOT" add -A
git -C "$ROOT" commit -q -m "Release $(echo "$added" | paste -sd ',' - | sed 's/,/, /g')"
git -C "$ROOT" log -1 --format='Committed %h: %s'

# What changed in a release, one "- " line each: for TMDb Helper and the fonts the hand-written
# notes of NOTES_<NAME>; a skin's news of the version (its addon.xml, one line per paragraph); for
# a Jellyfin fork the changelog lines of release.yaml that its previous release tag did not have
# yet (all of them for the first); for PlexKodiConnect and its helper add-ons the news of the
# version in addon.xml as it is, headings included; for Jellybear and the Home Assistant Remote the
# lines of their news (it holds only the version's)
notes() { # name source commit [tag prefix]
    if [ "$1" = fonts ] || [ "$1" = tmdbhelper ]; then
        cat "$(notes_file "$1")"
    elif [ "$1" = pkc ] || [ "$1" = pkcmovies ] || [ "$1" = pkctvshows ]; then
        # the first block of <news>, without its "version ..." line
        git -C "$2" show "$3:addon.xml" | sed -n '/<news>/,/<\/news>/p' | sed '1s/.*<news>//' |
            sed -n '2,${/^ *$/q;p}' | sed 's/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g'
    elif [ "$1" = jellybear ] || [ "$1" = haremote ]; then
        addon_xml=plugin.video.jellybear/addon.xml
        [ "$1" = jellybear ] || addon_xml=script.ha.remote/addon.xml
        # (a news of one line opens and closes on it: a sed range would run on to the end)
        git -C "$2" show "$3:$addon_xml" | awk '/<news>/ { on = 1 } on { print } /<\/news>/ { exit }' |
            sed '1s/.*<news> *[0-9][0-9.]* - //; s/<\/news>.*//' | sed '/^ *$/d; s/^ *//; s/^/- /' |
            sed 's/&lt;/</g; s/&gt;/>/g; s/&quot;/"/g; s/&apos;/'"'"'/g; s/&amp;/\&/g'
    elif [ "$1" = nightcity ] || [ "$1" = confuse ]; then
        addon_xml=addon.xml
        [ "$1" = nightcity ] || addon_xml=$CONFUSE_ADDON
        # the paragraphs ([CR]) of the version, up to the one that starts the version before
        git -C "$2" show "$3:$addon_xml" | tr '\n' ' ' | sed -n 's/.*<news>\([^<]*\)<\/news>.*/\1/p' |
            sed 's/\[CR\]/\n/g' |
            awk 'NR == 1 { sub(/^ *[0-9][0-9.]* - /, ""); print; next } /^ *[0-9][0-9.]* - / { exit } { print }' |
            sed 's/^ *//; /^$/d; s/^/- /' | sed 's/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g'
    else
        before=$(git -C "$2" describe --tags --match 'v*-*' --abbrev=0 "$3^" 2>/dev/null || true)
        git -C "$2" show "$3:release.yaml" | sed -n 's/^  + //p' | while read -r line; do
            if [ -z "$before" ] || ! git -C "$2" show "$before:release.yaml" | grep -qxF "  + $line"; then
                echo "- $line"
            fi
        done
    fi
}

# Tag every released add-on in its source repository at the commit it was built from, annotated
# with what changed: v<version>, without the epoch and the +py3 of the forks (1:1.0.2-5+py3 ->
# v1.0.2-5), so a fork's tag never takes the name of an upstream one (v1.0.2). Confuse shares its
# source repository with Nightcity, so its tags are confuse-v<version>; the font add-ons share
# theirs, so theirs are <region>-v<version> (jp-v0.1.0)
echo "$added" | while read -r id version; do
    case $id in
        plugin.video.jellyfin) name=jellyfin ;;
        plugin.video.jellycon) name=jellycon ;;
        skin.nightcity) name=nightcity ;;
        skin.confuse) name=confuse ;;
        plugin.video.themoviedb.helper) name=tmdbhelper ;;
        plugin.video.plexkodiconnect) name=pkc ;;
        plugin.video.plexkodiconnect.movies) name=pkcmovies ;;
        plugin.video.plexkodiconnect.tvshows) name=pkctvshows ;;
        resource.font.nightcity.*) name=fonts ;;
        plugin.video.jellybear) name=jellybear ;;
        script.ha.remote) name=haremote ;;
        *) continue ;;
    esac
    set -- $(echo "$sources" | grep "^$name ")
    source=$2 commit=$3
    tag=v$(echo "$version" | sed 's/^[0-9]*://; s/+py3$//')
    prefix=
    [ "$name" != confuse ] || prefix=confuse-
    [ "$name" != fonts ] || prefix=${id##*.}-
    tag=$prefix$tag
    if git -C "$source" rev-parse --verify --quiet "refs/tags/$tag" >/dev/null; then
        echo "warning: $source already has tag $tag, left as it is" >&2
        continue
    fi
    # tagged by whoever made the release commit
    git -C "$source" -c user.name="$(git -C "$ROOT" log -1 --format=%cn)" -c user.email="$(git -C "$ROOT" log -1 --format=%ce)" \
        tag -a "$tag" -F - "$commit" <<EOF
Release $id $version

$(notes "$name" "$source" "$commit" "$prefix")
EOF
    echo "Tagged $name $tag at $(git -C "$source" rev-parse --short "$commit"): git -C $source push origin $tag"
done
echo "Check with git show --stat, then git push (and push the tags above)."
