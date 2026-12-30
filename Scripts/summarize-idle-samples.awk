# Judges the runtime gate's samples, one per second: CPU percent, resident KiB, footprint bytes.
#
# Growth is how far the footprint rises above any earlier sample. The footprint is the memory the app itself holds,
# compressed or not. Resident memory says nothing about growth: macOS takes it back from an idle app when other
# programs need it, which looks like a change of tens of MiB, and compresses a leak out of sight.
#
# Needs maximum_average_cpu, maximum_sample_cpu, maximum_rss and maximum_growth. Exits 1 over a limit, 2 on bad input.
NF != 3 || $1 !~ /^[0-9]+([.][0-9]+)?$/ || $2 !~ /^[1-9][0-9]*$/ || $3 !~ /^[1-9][0-9]*$/ { invalid = 1; exit }
{
  footprint = $3 / 1024
  cpu_sum += $1
  if ($1 > cpu_max) cpu_max = $1
  if ($2 > max_rss) max_rss = $2
  if (NR == 1 || footprint < lowest) lowest = footprint
  if (footprint > max_footprint) max_footprint = footprint
  if (footprint - lowest > growth) growth = footprint - lowest
}
END {
  if (invalid || NR == 0) {
    print "unreadable sample " NR
    exit 2
  }
  average_cpu = cpu_sum / NR
  printf "average_cpu=%.3f max_cpu=%.3f max_rss_kib=%d max_footprint_kib=%d footprint_growth_kib=%d", \
    average_cpu, cpu_max, max_rss, max_footprint, growth
  if (average_cpu > maximum_average_cpu || cpu_max > maximum_sample_cpu ||
      max_rss > maximum_rss || growth > maximum_growth) exit 1
}
