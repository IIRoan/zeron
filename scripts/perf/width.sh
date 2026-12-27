cd "$(dirname "$0")"
r=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup); mkdir -p $r/x; echo $$ > $r/x/cgroup.procs; echo +cpu > $r/cgroup.subtree_control
cat > /tmp/zw.rs <<'R'
fn main(){println!("{}",std::thread::available_parallelism().unwrap())}
R
rustc -o /tmp/zw /tmp/zw.rs 2>/dev/null
printf 'package main\nimport ("fmt";"runtime")\nfunc main(){fmt.Println(runtime.GOMAXPROCS(0))}\n' > /tmp/zw.go; command -v go >/dev/null && go build -o /tmp/zwgo /tmp/zw.go 2>/dev/null
for q in max 600000; do echo "$q 100000" > $r/x/cpu.max; echo "cpu.max=$q:  rust/cargo=$(/tmp/zw)  node=$(node -p 'os.availableParallelism()') node.cpus=$(node -p 'os.cpus().length')  bun=$(bun -e 'console.log(require("os").availableParallelism())') bun.hw=$(bun -e 'console.log(navigator.hardwareConcurrency)')  go=$([ -x /tmp/zwgo ] && /tmp/zwgo)  nproc=$(nproc)  python=$(python3 -c 'import os;print(os.process_cpu_count())')  java=$(command -v java >/dev/null && echo 'System.out.println(Runtime.getRuntime().availableProcessors());' | jshell -s - 2>/dev/null)"; done
echo "affinity 0-5: rust=$(taskset -c 0-5 /tmp/zw) node=$(taskset -c 0-5 node -p 'os.availableParallelism()') node.cpus=$(taskset -c 0-5 node -p 'os.cpus().length') bun=$(taskset -c 0-5 bun -e 'console.log(require("os").availableParallelism())') bun.hw=$(taskset -c 0-5 bun -e 'console.log(navigator.hardwareConcurrency)') go=$([ -x /tmp/zwgo ] && taskset -c 0-5 /tmp/zwgo) nproc=$(taskset -c 0-5 nproc)"
rm -f /tmp/zw /tmp/zw.rs /tmp/zw.go /tmp/zwgo
