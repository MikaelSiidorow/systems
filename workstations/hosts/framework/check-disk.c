#include <blkid/blkid.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 2)
        return 1;
    blkid_probe probe = blkid_new_probe_from_filename(argv[1]);
    if (!probe)
        return 1;

    // Check the header separately. Some partition probes ignore read errors.
    char header[64 * 1024];
    int blank =
        pread(blkid_probe_get_fd(probe), header, sizeof header, 0) == sizeof header &&
        blkid_probe_enable_superblocks(probe, 1) == 0 &&
        blkid_probe_set_superblocks_flags(probe, BLKID_SUBLKS_DEFAULT | BLKID_SUBLKS_BADCSUM) == 0 &&
        blkid_probe_enable_partitions(probe, 1) == 0 &&
        blkid_probe_set_partitions_flags(probe, BLKID_PARTS_MAGIC | BLKID_PARTS_FORCE_GPT) == 0 &&
        blkid_do_probe(probe) == BLKID_PROBE_NONE;
    blkid_free_probe(probe);
    return !blank;
}
