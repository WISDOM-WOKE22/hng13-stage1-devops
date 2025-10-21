# 🚀 Automated Docker Deployment Script

A robust, production-grade Bash script that automates the complete setup, deployment, and configuration of Dockerized applications on remote Linux servers with Nginx reverse proxy.

## 📋 Table of Contents

- [Features](#-features)
- [Prerequisites](#-prerequisites)
- [Installation](#-installation)
- [Usage](#-usage)
- [Configuration](#-configuration)
- [Examples](#-examples)
- [Troubleshooting](#-troubleshooting)
- [Script Architecture](#-script-architecture)
- [Error Codes](#-error-codes)
- [Logging](#-logging)
- [Security](#-security)
- [Contributing](#-contributing)

## ✨ Features

- **🔐 Secure Authentication**: Uses Personal Access Tokens (PAT) for Git operations
- **🔄 Idempotent Deployment**: Safe to run multiple times without breaking existing setups
- **🌐 Nginx Integration**: Automatic reverse proxy configuration
- **📊 Comprehensive Logging**: Detailed logs with timestamps
- **🛡️ Error Handling**: Robust error handling with meaningful exit codes
- **🧹 Cleanup Support**: `--cleanup` flag to remove all deployed resources
- **✅ Health Checks**: Validates deployment success
- **🔧 Environment Setup**: Automatically installs Docker, Docker Compose, and Nginx
- **📱 Cross-Platform**: POSIX-compatible shell script

## 🔧 Prerequisites

### Local Machine Requirements
- **Git** - For repository operations
- **SSH** - For remote server connectivity
- **rsync** - For file synchronization
- **curl** - For downloading packages
- **Bash/Sh** - POSIX-compatible shell

### Remote Server Requirements
- **Linux Server** (Ubuntu/Debian recommended)
- **SSH Access** with key-based authentication
- **Sudo privileges** for package installation
- **Internet connectivity** for downloading packages

### GitHub Requirements
- **Personal Access Token (PAT)** with `repo` scope for private repositories
- **Repository** containing either:
  - `Dockerfile` for single-container deployments
  - `docker-compose.yml` for multi-container deployments

## 📦 Installation

1. **Clone or download the script:**
   ```bash
   git clone <repository-url>
   cd hng-stage1
   ```

2. **Make the script executable:**
   ```bash
   chmod +x deploy.sh
   ```

3. **Verify prerequisites:**
   ```bash
   # Check if required commands are available
   command -v git ssh rsync curl
   ```

## 🚀 Usage

### Basic Usage

```bash
./deploy.sh
```

The script will interactively prompt for all required parameters:

```
[INFO] Starting deployment process...
[INFO] Script version: 1.0.0
[INFO] Log file: deploy_20250120_143022.log
[INFO] Checking required commands...
[INFO] All required commands found
[INFO] Starting main deployment flow...
[INFO] Collecting deployment parameters...

Git Repository URL: https://github.com/username/my-app.git
Personal Access Token: ghp_xxxxxxxxxxxxxxxxxxxx
Branch name [main]: 
SSH Username: ubuntu
SSH Server IP/Hostname: 192.168.1.100
SSH Key Path [/Users/username/.ssh/id_rsa]: 
Application Port [3000]: 
```

### Cleanup Mode

```bash
./deploy.sh --cleanup
```

This will remove all deployed resources from the remote server.

### Help

```bash
./deploy.sh --help
```

## ⚙️ Configuration

### Required Parameters

| Parameter | Description | Example | Validation |
|-----------|-------------|---------|------------|
| **Git Repository URL** | Full URL to your Git repository | `https://github.com/user/repo.git` | Must end with `.git` |
| **Personal Access Token** | GitHub PAT with repo access | `ghp_xxxxxxxxxxxx` | Minimum 20 characters |
| **Branch Name** | Git branch to deploy | `main`, `develop` | Defaults to `main` |
| **SSH Username** | Remote server username | `ubuntu`, `root` | Alphanumeric + `._-` |
| **SSH Server** | Server IP or hostname | `192.168.1.100`, `server.com` | Valid hostname/IP |
| **SSH Key Path** | Path to SSH private key | `~/.ssh/id_rsa` | Must exist and be readable |
| **Application Port** | Internal container port | `3000`, `8080` | 1-65535 |

### Optional Parameters

- **Branch name**: Defaults to `main` if not specified
- **SSH Key Path**: Defaults to `$HOME/.ssh/id_rsa`
- **Application Port**: Defaults to `3000`

## 📚 Examples

### Example 1: Deploy a Node.js Application

```bash
# Repository: https://github.com/username/nodejs-app.git
# Branch: main
# Server: ubuntu@192.168.1.100
# Port: 3000

./deploy.sh
```

**Input:**
```
Git Repository URL: https://github.com/username/nodejs-app.git
Personal Access Token: ghp_xxxxxxxxxxxxxxxxxxxx
Branch name [main]: 
SSH Username: ubuntu
SSH Server IP/Hostname: 192.168.1.100
SSH Key Path [/Users/username/.ssh/id_rsa]: 
Application Port [3000]: 
```

### Example 2: Deploy from a Different Branch

```bash
./deploy.sh
```

**Input:**
```
Git Repository URL: https://github.com/username/my-app.git
Personal Access Token: ghp_xxxxxxxxxxxxxxxxxxxx
Branch name [main]: develop
SSH Username: ubuntu
SSH Server IP/Hostname: my-server.com
SSH Key Path [/Users/username/.ssh/id_rsa]: /path/to/custom/key
Application Port [3000]: 8080
```

### Example 3: Non-Interactive Deployment (Testing)

```bash
# For testing purposes
printf "https://github.com/username/app.git\nghp_token\nmain\nubuntu\n192.168.1.100\n~/.ssh/id_rsa\n3000\n" | ./deploy.sh
```

### Example 4: Cleanup Deployment

```bash
./deploy.sh --cleanup
```

**Input:**
```
Git Repository URL: https://github.com/username/app.git
Personal Access Token: ghp_xxxxxxxxxxxxxxxxxxxx
Branch name [main]: 
SSH Username: ubuntu
SSH Server IP/Hostname: 192.168.1.100
SSH Key Path [/Users/username/.ssh/id_rsa]: 
Application Port [3000]: 
```

## 🔍 Troubleshooting

### Common Issues

#### 1. SSH Connection Failed
```
[ERR] SSH connection failed
```
**Solution:**
- Verify SSH key exists and is readable
- Test SSH connection manually: `ssh -i /path/to/key user@host`
- Check if SSH key is added to remote server's authorized_keys

#### 2. Git Clone Failed
```
[ERR] Git operations failed
```
**Solution:**
- Verify Personal Access Token has correct permissions
- Check repository URL format
- Ensure repository exists and is accessible

#### 3. Docker Build Failed
```
[ERR] Application deployment failed
```
**Solution:**
- Check Dockerfile syntax
- Verify all required files are present
- Check container logs: `docker logs <container-name>`

#### 4. Nginx Configuration Failed
```
[ERR] Nginx configuration failed
```
**Solution:**
- Check Nginx syntax: `sudo nginx -t`
- Verify port is not already in use
- Check Nginx error logs: `sudo journalctl -u nginx`

### Debug Mode

Enable verbose logging by checking the log file:
```bash
tail -f deploy_YYYYMMDD_HHMMSS.log
```

### Manual Verification

After deployment, verify manually:

```bash
# Check if container is running
ssh user@server "docker ps"

# Check Nginx status
ssh user@server "sudo systemctl status nginx"

# Test application
curl http://server-ip
```

## 🏗️ Script Architecture

### Main Functions

1. **`collect_inputs()`** - Interactive parameter collection with validation
2. **`git_operations()`** - Secure Git clone/pull with PAT authentication
3. **`test_ssh()`** - SSH connectivity verification
4. **`prepare_remote()`** - Remote environment setup (Docker, Nginx)
5. **`deploy_app()`** - Application deployment via Docker
6. **`configure_nginx()`** - Nginx reverse proxy configuration
7. **`validate_deployment()`** - Health checks and validation
8. **`cleanup_deployment()`** - Resource cleanup

### Flow Diagram

```mermaid
graph TD
    A[Start Script] --> B[Check Prerequisites]
    B --> C[Collect Parameters]
    C --> D[Validate Inputs]
    D --> E[Git Operations]
    E --> F[Test SSH]
    F --> G[Prepare Remote]
    G --> H[Deploy Application]
    H --> I[Configure Nginx]
    I --> J[Validate Deployment]
    J --> K[Success]
    
    C --> L[Input Validation Loop]
    L --> C
    
    M[Cleanup Mode] --> N[Collect Parameters]
    N --> O[Cleanup Resources]
    O --> P[Exit]
```

## 📊 Error Codes

| Code | Stage | Description |
|------|-------|-------------|
| 10 | Input | Invalid or missing input parameters |
| 20 | Git | Git operations failed |
| 30 | Local | Local command execution failed |
| 40 | SSH | SSH connectivity issues |
| 50 | Remote | Remote environment setup failed |
| 60 | Deploy | Application deployment failed |
| 70 | Nginx | Nginx configuration failed |
| 130 | Signal | Script interrupted (Ctrl+C) |
| 143 | Signal | Script terminated |

## 📝 Logging

### Log File Format
- **Filename**: `deploy_YYYYMMDD_HHMMSS.log`
- **Location**: Current working directory
- **Format**: `[LEVEL] message`

### Log Levels
- **INFO**: General information and progress
- **WARN**: Warnings and non-critical issues
- **ERR**: Errors and failures
- **RUN**: Command execution logs

### Example Log Output
```
[INFO] Starting deployment process...
[INFO] Script version: 1.0.0
[INFO] Log file: deploy_20250120_143022.log
[INFO] Checking required commands...
[INFO] All required commands found
[INFO] Starting main deployment flow...
[INFO] Collecting deployment parameters...
[INFO] Parameters collected successfully
[INFO] Repository: https://github.com/username/app.git
[INFO] Branch: main
[INFO] SSH: ubuntu@192.168.1.100
[INFO] App Port: 3000
[INFO] Setting up Git operations...
[RUN] git clone https://github.com/username/app.git
[INFO] Git operations completed successfully
[INFO] Testing SSH connectivity...
[RUN] ssh -i /path/to/key -o ConnectTimeout=10 -o BatchMode=yes ubuntu@192.168.1.100 "echo 'SSH connection successful'"
[INFO] SSH connectivity verified
```

## 🔒 Security

### Security Features
- **PAT Authentication**: Secure Git operations without storing credentials
- **SSH Key-based**: No password authentication required
- **Temporary Files**: Automatic cleanup of sensitive temporary files
- **Input Validation**: Prevents injection attacks
- **Error Handling**: No sensitive information in error messages

### Security Best Practices
1. **Use strong SSH keys** (RSA 2048+ or Ed25519)
2. **Rotate Personal Access Tokens** regularly
3. **Limit PAT permissions** to minimum required
4. **Use non-root users** for deployment
5. **Monitor log files** for suspicious activity

### File Permissions
```bash
# Script should be executable
chmod +x deploy.sh

# SSH key should be readable only by owner
chmod 600 ~/.ssh/id_rsa

# Log files should be readable by owner
chmod 644 deploy_*.log
```

## 🧪 Testing

### Test Script
Create a test script to verify functionality:

```bash
#!/bin/bash
# test-deploy.sh

# Test with a public repository
printf "https://github.com/nginx/nginx.git\nghp_test_token\nmain\ntestuser\n192.168.1.100\n/tmp/test_key\n80\n" | ./deploy.sh --cleanup
```

### Manual Testing Steps
1. **Test parameter collection** with various inputs
2. **Test SSH connectivity** to remote server
3. **Test Git operations** with valid/invalid tokens
4. **Test Docker deployment** with sample application
5. **Test Nginx configuration** and proxy functionality
6. **Test cleanup functionality**

## 🤝 Contributing

### Development Setup
1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Test thoroughly
5. Submit a pull request

### Code Style
- Use POSIX-compatible shell syntax
- Follow existing naming conventions
- Add comments for complex logic
- Include error handling
- Test with multiple shell implementations

### Testing Requirements
- Test with both interactive and non-interactive modes
- Verify error handling and edge cases
- Test with different operating systems
- Validate security considerations

## 📄 License

This project is licensed under the MIT License - see the LICENSE file for details.

## 🆘 Support

### Getting Help
1. Check the troubleshooting section
2. Review log files for error details
3. Test with minimal configuration
4. Open an issue with detailed information

### Reporting Issues
When reporting issues, please include:
- Operating system and version
- Script version
- Complete error message
- Log file contents
- Steps to reproduce

### Feature Requests
For feature requests, please include:
- Use case description
- Expected behavior
- Proposed implementation (if applicable)

---

**Made with ❤️ for DevOps Stage 1**