# NVMe 4-Corner Performance Test with SMART Logging

A comprehensive bash script for testing NVMe SSD performance with automated SMART health monitoring. This tool performs standardized 4-corner tests (Sequential Read/Write, Random Read/Write) and logs detailed SMART data for each tested drive.

## Features

- **4-Corner Performance Testing**
  - Sequential Write (128KB block size)
  - Sequential Read (128KB block size)
  - Random Write (4KB block size)
  - Random Read (4KB block size)

- **SMART Health Monitoring**
  - Automatic collection of post-test SMART data
  - Organized by drive serial number
  - Includes temperature, wear level, data units read/written
  - Error logs and self-test results

- **Flexible Output Options**
  - CSV format for easy data analysis
  - JSON format for programmatic processing
  - Human-readable SMART logs

- **Safety Features**
  - Automatic detection of unmounted NVMe drives
  - Prevents testing on mounted filesystems
  - Device serial number verification

## Requirements

- **Operating System**: Linux (tested on Ubuntu)
- **Required Tools**:
  - `fio` - Flexible I/O tester
  - `nvme-cli` - NVMe management command line interface
  - `jq` - JSON processor
  - `lsblk` - List block devices
  - `awk` - Text processing

### Installation of Dependencies

#### Ubuntu/Debian
```bash
sudo apt-get update
sudo apt-get install fio nvme-cli jq util-linux gawk
```

#### RHEL/CentOS/Fedora
```bash
sudo yum install fio nvme-cli jq util-linux gawk
```

## Usage

### Basic Usage (Auto-detect all unmounted NVMe drives)
```bash
sudo bash 4_corner_test_with_smart.sh
```

### Specify Target Drives
```bash
sudo bash 4_corner_test_with_smart.sh /dev/nvme0n1 /dev/nvme1n1
```

### Test Multiple Drives with Pattern
```bash
sudo bash 4_corner_test_with_smart.sh /dev/nvme{0..12}n1
```

### Custom Test Duration
```bash
# Run 60-second tests instead of default 30 seconds
sudo bash 4_corner_test_with_smart.sh --seconds 60 /dev/nvme0n1
```

### Custom Output Paths
```bash
sudo bash 4_corner_test_with_smart.sh \
  --csv-out /var/log/nvme_results.csv \
  --smart-dir /var/log/smart_logs \
  /dev/nvme{0..3}n1
```

### Disable CSV Output
```bash
sudo bash 4_corner_test_with_smart.sh --no-csv /dev/nvme0n1
```

## Command Line Options

| Option | Description | Default |
|--------|-------------|---------|
| `--seconds N` | Test duration per workload (in seconds) | 30 |
| `--csv-out FILE` | CSV output file path | `./fio_nvme_results_TIMESTAMP.csv` |
| `--smart-dir DIR` | SMART logs directory | `./smart_logs_TIMESTAMP/` |
| `--no-csv` | Disable CSV output | Enabled |
| `--no-json` | Disable JSON output | Disabled by default |
| `-h, --help` | Show help message | - |

## Output Files

### CSV Output Format
```csv
device,serial,firmware,model,seq_write_gbps,seq_read_gbps,rand_write_iops,rand_read_iops,temperature_c,critical_warning,percent_used,avail_spare,data_units_read,data_units_written,smart_log_file
/dev/nvme0n1,S12345,1.0.0,Samsung SSD 980 PRO,6.543,7.123,450000,520000,45,0,5,100,1234567,2345678,./smart_logs_../ABC123_20241117_143022.txt
```

### Directory Structure
```
project_root/
├── 4_corner_test_with_smart.sh
├── fio_nvme_results_20241117_143022.csv
└── smart_logs_20241117_143022/
    ├── ABC123_20241117_143025.txt        # Human-readable SMART log
    ├── ABC123_20241117_143025.json       # JSON SMART data
    ├── XYZ789_20241117_143530.txt
    └── XYZ789_20241117_143530.json
```

### SMART Log Contents
Each SMART log file includes:
- **SMART Health Information**: Temperature, wear level, available spare
- **Device Self-test Log**: Latest self-test results
- **Error Log**: Any logged errors
- **Data Units**: Total data read/written

## Test Parameters

### Sequential Tests
- **Block Size**: 128 KB
- **Queue Depth**: 32
- **Number of Jobs**: 1
- **I/O Engine**: libaio
- **Direct I/O**: Enabled

### Random Tests
- **Block Size**: 4 KB
- **Queue Depth**: 32
- **Number of Jobs**: 16
- **I/O Engine**: libaio
- **Direct I/O**: Enabled

## Performance Metrics

- **Sequential Write/Read**: Reported in GB/s (Gigabytes per second)
- **Random Write/Read**: Reported in IOPS (I/O Operations Per Second)

## SMART Parameters Monitored

| Parameter | Description |
|-----------|-------------|
| Temperature | Current drive temperature (°C) |
| Critical Warning | Health status flags |
| Percent Used | Percentage of rated endurance used |
| Available Spare | Remaining spare capacity (%) |
| Data Units Read | Total data read (512-byte units) |
| Data Units Written | Total data written (512-byte units) |

## Safety Considerations

⚠️ **WARNING**: This script performs destructive write operations!

- **Data Loss**: All data on tested drives will be destroyed
- **Mounted Drives**: The script automatically skips mounted drives
- **Backup**: Always backup important data before testing
- **Root Required**: Must run with sudo/root privileges

## Troubleshooting

### "No eligible NVMe namespaces found"
- Ensure NVMe drives are installed and detected: `lsblk`
- Verify drives are not mounted: `mount | grep nvme`
- Check NVMe devices: `ls -l /dev/nvme*`

### "ERROR: missing fio/nvme/jq"
Install the missing dependency using your package manager.

### Permission Denied
Run the script with sudo:
```bash
sudo bash 4_corner_test_with_smart.sh
```

### Low Performance Results
- Check for background processes: `top` or `htop`
- Verify drive is not in power-saving mode
- Ensure sufficient cooling for thermal throttling prevention
- Check for drive firmware updates

## Example Output

```
[INFO] Targets: /dev/nvme0n1 /dev/nvme1n1
[INFO] Per-test runtime: 30s
[INFO] CPU allow list: 0-15
[INFO] SMART logs dir: ./smart_logs_20241117_143022
[INFO] JSON out: disabled
[INFO] CSV  out: ./fio_nvme_results_20241117_143022.csv

[RUN ] /dev/nvme0n1  SN=S5GXNX0T123456  FW=4L2QEXM7
[SMART] Collecting post-test SMART data for /dev/nvme0n1 (SN: S5GXNX0T123456)...
[OK  ] /dev/nvme0n1 -> SEQW=6.543 GB/s  SEQR=7.123 GB/s  RANDW=450000 IOPS  RANDR=520000 IOPS
[SMART] Temperature: 45°C, Health: 0, Used: 5%

[DONE] Summary CSV  -> ./fio_nvme_results_20241117_143022.csv
[DONE] SMART logs   -> ./smart_logs_20241117_143022
```

## CPU Core Detection

The script automatically detects available CPU cores using `nproc`. If unavailable, it defaults to 16 cores.

To manually check CPU cores:
```bash
nproc
# or
lscpu | grep "^CPU(s):"
```

## Contributing

Contributions are welcome! Please submit pull requests or open issues for:
- Bug fixes
- Feature enhancements
- Documentation improvements
- Platform compatibility updates

## License

This script is provided as-is without warranty. Use at your own risk.

## Author

Created for NVMe storage performance testing and health monitoring in data center environments.

## Changelog

### Version 1.0 (Current)
- Initial release
- 4-corner performance testing
- Post-test SMART logging
- CSV output format
- Serial number-based organization
- Automatic unmounted drive detection

## Related Tools

- [fio Documentation](https://fio.readthedocs.io/)
- [nvme-cli GitHub](https://github.com/linux-nvme/nvme-cli)
- [Linux NVMe Documentation](https://www.kernel.org/doc/html/latest/driver-api/nvme.html)

## Support

For issues and questions:
1. Check the Troubleshooting section
2. Review fio and nvme-cli documentation
3. Open an issue on GitHub with:
   - Script version
   - Operating system details
   - Error messages
   - Drive model information
