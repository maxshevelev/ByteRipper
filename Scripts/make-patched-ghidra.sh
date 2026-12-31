#!/bin/bash
# Makes the Ghidra the analyses run on: a copy of a stock install with the x86
# language and the NDS32 `standby`, `bmski33` and `push25` patched and compiled, and the decompiler's 32-bit x86 stack
# parameters, its reading of named constants, its printing of enum values
# that are no member and of a bitfield written to and read from volatile memory corrected,
# `} else` on one line, a store shared by branches split back into them,
# a bit field of a RAM byte written in one branch printed as that field,
# a masked value a branch has shown to be zero printed as 0, a field of
# several bits written with a constant printed as that field, a short tail
# that ends in a return copied into each branch that jumps to it, a tree
# of compares of one value folded into a switch, a byte or halfword write
# to a wider structure of bit fields printed as its fields, a bit test after
# branches that pick a byte of it made in each branch, and the cases of a Keil
# C51 switch printed with the values of its table; and
# rebuilt; the
# stock install left as it was.
#
#   Scripts/make-patched-ghidra.sh <stock ghidra home> <new folder>
#
# Why the patches exist is in Skills/ghidra-uefi/language-patch/README.md. The
# copy carries two markers, `byteripper-language-patch` and
# `byteripper-decompiler-patch`: the first line of each names its patches (the
# language marker's as `<processor>:<patch>`, joined by `+`, so a module's
# recipe names only its own processor's), the
# rest are the built files' hashes, which the exporter, the owner's `hello` and
# the doctor read. Name the copy's folder in `ghidraHome`.
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "usage: $0 <stock ghidra home> <new folder>" >&2
    exit 2
fi
stock="$1"
copy="$2"
here="$(cd "$(dirname "$0")" && pwd)"
patches="$here/../Skills/ghidra-uefi/language-patch"
[ -d "$patches" ] || patches="$here/../ghidra/language-patch"
id=descriptor-tables-1
decompiler_id=stack-params-1
equates_id=equates-1
nds32_id=nds32-standby-1
bmski_id=nds32-bmski33-1
push25_id=nds32-push25-1
enum_id=enum-values-2
volatile_id=volatile-bitfields-1
reads_id=volatile-reads-1
brace_id=brace-else-1
split_id=split-store-1
ramfields_id=ram-bitfields-1
zero_id=known-zero-1
multibit_id=multibit-fields-1
tail_id=tail-split-2
switch_id=compare-switch-1
flat_id=flat-bitfields-1
joined_id=joined-reads-1
keil_id=keil-cases-1
languages=Ghidra/Processors/x86/data/languages
nds32=Ghidra/Processors/NDS32/data/languages
cpp=Ghidra/Features/Decompiler/src/decompile/cpp
java=Ghidra/Framework/SoftwareModeling/src/main/java
modeling=Ghidra/Framework/SoftwareModeling/lib/SoftwareModeling.jar
# The ia.sinc this patch was made against; another Ghidra's is looked at first.
source_sha=32a723931726561212b1f51c05d0d4324e880c4a49958e16bdc80e5066e98115

[ -x "$stock/support/sleigh" ] || { echo "$stock: no support/sleigh there" >&2; exit 1; }
[ ! -e "$copy" ] || { echo "$copy exists; name a new folder" >&2; exit 1; }
have="$(shasum -a 256 "$stock/$languages/ia.sinc" | cut -d' ' -f1)"
if [ "$have" != "$source_sha" ]; then
    echo "$stock/$languages/ia.sinc is not the file $id was made against: read the patch against it first" >&2
    exit 1
fi
# The decompiler's fspec.cc the second patch was made against.
fspec_sha=7c3a974621f5abcc663e6290b8dbea5d7a98b711b945057d2aee152942990359
have="$(shasum -a 256 "$stock/$cpp/fspec.cc" | cut -d' ' -f1)"
if [ "$have" != "$fspec_sha" ]; then
    echo "$stock/$cpp/fspec.cc is not the file $decompiler_id was made against: read the patch against it first" >&2
    exit 1
fi
# The decompiler's coreaction.cc the third patch was made against.
coreaction_sha=c41b8f4563591820a8a9904f4b745a631e6470d6484b9967dbe465dc28863876
have="$(shasum -a 256 "$stock/$cpp/coreaction.cc" | cut -d' ' -f1)"
if [ "$have" != "$coreaction_sha" ]; then
    echo "$stock/$cpp/coreaction.cc is not the file $equates_id was made against: read the patch against it first" >&2
    exit 1
fi
# The decompiler's type.cc the fifth patch was made against.
type_sha=9f9be61b6026add7e79ad5afde3f459d839898e50b743d0980ba1103b42aeacf
have="$(shasum -a 256 "$stock/$cpp/type.cc" | cut -d' ' -f1)"
if [ "$have" != "$type_sha" ]; then
    echo "$stock/$cpp/type.cc is not the file $enum_id was made against: read the patch against it first" >&2
    exit 1
fi
# The decompiler's bitfield.cc and printc.cc the sixth patch was made against.
bitfield_sha=d8b05838cdc39acc6dff17c60b97d0ae7149b96d3fd0e074ea44a08f5b7548c9
printc_sha=65264c9a35daa2168a6318ffc361c1a92ce755f4a8608ebcd40eee2f0012418f
for pair in "bitfield.cc:$bitfield_sha" "printc.cc:$printc_sha"; do
    have="$(shasum -a 256 "$stock/$cpp/${pair%%:*}" | cut -d' ' -f1)"
    if [ "$have" != "${pair#*:}" ]; then
        echo "$stock/$cpp/${pair%%:*} is not the file $volatile_id was made against: read the patch against it first" >&2
        exit 1
    fi
done
# The decompiler's files the tail and switch patches were made against, and
# no earlier patch changes.
for pair in "blockaction.cc:f0712134d141d6e456c1783cc372777bf1b773ce83c4ab15b3506e4f3f0ef53c" \
            "funcdata_block.cc:31b139cb7d7a929b98d674732576521e138a0d5c5ce96d146cdf1f1076358c30" \
            "comment.cc:5983ec37f7048cdb30d0ddef9cb4ff74fce35d887d3a75be4c852f70dd4fafcb" \
            "jumptable.cc:01149da3073a055005062fd6b81c177cdaa9ca5f4765c4b7994435c5267a5537"; do
    have="$(shasum -a 256 "$stock/$cpp/${pair%%:*}" | cut -d' ' -f1)"
    if [ "$have" != "${pair#*:}" ]; then
        echo "$stock/$cpp/${pair%%:*} is not the file $tail_id and $switch_id were made against: read the patches against it first" >&2
        exit 1
    fi
done
# The NDS32 nds32.sinc the fourth patch was made against.
nds32_sha=b045960a0ca508dd2162bf577e0e3727a5e4933d6c9684acd7b02cdae33fff63
have="$(shasum -a 256 "$stock/$nds32/nds32.sinc" | cut -d' ' -f1)"
if [ "$have" != "$nds32_sha" ]; then
    echo "$stock/$nds32/nds32.sinc is not the file $nds32_id was made against: read the patch against it first" >&2
    exit 1
fi
if [ -e "$stock/byteripper-language-patch" ]; then
    echo "$stock already carries a language patch: start from a stock install" >&2
    exit 1
fi

# What differs by system: where a JDK is found, the compiler, and the name
# Ghidra gives the decompiler's folder.
case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) os=mac_arm_64 ;;
    Darwin-*) os=mac_x86_64 ;;
    Linux-aarch64) os=linux_arm_64 ;;
    Linux-*) os=linux_x86_64 ;;
    *) echo "no decompiler build for $(uname -s)" >&2; exit 1 ;;
esac
if [ "$(uname -s)" = Darwin ]; then
    export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home -v 25+)}"
    cxx="clang++ -std=c++11"
else
    export JAVA_HOME="${JAVA_HOME:-$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")}"
    cxx="g++ -std=c++11"
fi
# A clone where the file system makes one (APFS), a copy elsewhere; both into
# the folder made here, so a clone that fails halfway is copied over.
mkdir -p "$copy"
cp -c -R "$stock/." "$copy/" 2>/dev/null || cp -Rp "$stock/." "$copy/"
patch -s -p1 -d "$copy" < "$patches/$id.patch"
patch -s -p1 -d "$copy" < "$patches/$nds32_id.patch"
patch -s -p1 -d "$copy" < "$patches/$bmski_id.patch"
patch -s -p1 -d "$copy" < "$patches/$push25_id.patch"
# The decompiler: ParamEntry in its C++ and in the Java that hands the
# decompiler its storage, both from the sources the install ships.
mkdir -p "$copy/$java"
unzip -q -o "$stock/Ghidra/Framework/SoftwareModeling/lib/SoftwareModeling-src.zip" \
    ghidra/program/model/lang/ParamEntry.java -d "$copy/$java"
patch -s -p1 -d "$copy" < "$patches/$decompiler_id.patch"
patch -s -p1 -d "$copy" < "$patches/$equates_id.patch"
patch -s -p1 -d "$copy" < "$patches/$enum_id.patch"
patch -s -p1 -d "$copy" < "$patches/$volatile_id.patch"
patch -s -p1 -d "$copy" < "$patches/$reads_id.patch"
patch -s -p1 -d "$copy" < "$patches/$brace_id.patch"
patch -s -p1 -d "$copy" < "$patches/$split_id.patch"
patch -s -p1 -d "$copy" < "$patches/$ramfields_id.patch"
patch -s -p1 -d "$copy" < "$patches/$zero_id.patch"
patch -s -p1 -d "$copy" < "$patches/$multibit_id.patch"
patch -s -p1 -d "$copy" < "$patches/$tail_id.patch"
patch -s -p1 -d "$copy" < "$patches/$switch_id.patch"
patch -s -p1 -d "$copy" < "$patches/$flat_id.patch"
patch -s -p1 -d "$copy" < "$patches/$joined_id.patch"
patch -s -p1 -d "$copy" < "$patches/$keil_id.patch"
build="$(mktemp -d)"
# The times kept, or `make` takes the parsers Ghidra ships for stale and asks
# for a bison to write them again.
cp -Rp "$copy/$cpp/." "$build/"
make -s -C "$build" -j8 ghidra_opt CXX="$cxx" >/dev/null
[ -d "$copy/Ghidra/Features/Decompiler/os/$os" ] || { echo "$copy: no decompiler for $os to replace" >&2; exit 1; }
cp "$build/ghidra_opt" "$copy/Ghidra/Features/Decompiler/os/$os/decompile"
rm -rf "$build"
classes="$(mktemp -d)"
"$JAVA_HOME/bin/javac" -nowarn -d "$classes" -cp "$(find "$copy/Ghidra" -name '*.jar' | tr '\n' ':')" \
    "$copy/$java/ghidra/program/model/lang/ParamEntry.java"
(cd "$classes" && "$JAVA_HOME/bin/jar" uf "$copy/$modeling" ghidra/program/model/lang/ParamEntry*.class)
rm -rf "$classes"
{
    echo "$decompiler_id+$equates_id+$enum_id+$volatile_id+$reads_id+$brace_id+$split_id+$ramfields_id+$zero_id+$multibit_id+$tail_id+$switch_id+$flat_id+$joined_id+$keil_id"
    (cd "$copy" && shasum -a 256 "Ghidra/Features/Decompiler/os/$os/decompile" "$modeling")
} > "$copy/byteripper-decompiler-patch"
for spec in x86.slaspec x86-64.slaspec; do
    (cd "$copy/$languages" && "$copy/support/sleigh" "$spec" >/dev/null)
done
for spec in nds32le.slaspec nds32be.slaspec; do
    (cd "$copy/$nds32" && "$copy/support/sleigh" "$spec" >/dev/null)
done
{
    echo "x86:$id+NDS32:$nds32_id+NDS32:$bmski_id+NDS32:$push25_id"
    (cd "$copy" && shasum -a 256 "$languages/x86.sla" "$languages/x86-64.sla" "$nds32/nds32le.sla" "$nds32/nds32be.sla")
} > "$copy/byteripper-language-patch"
echo "made $copy: $id, $nds32_id, $bmski_id, $push25_id, $decompiler_id, $equates_id, $enum_id, $volatile_id, $reads_id, $brace_id, $split_id, $ramfields_id, $zero_id, $multibit_id, $tail_id, $switch_id, $flat_id, $joined_id, $keil_id"
sed -n '2,$p' "$copy/byteripper-language-patch"
sed -n '2,$p' "$copy/byteripper-decompiler-patch"
