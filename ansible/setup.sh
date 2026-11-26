#!/usr/bin/env bash

set -xe

# Install ansible collection depdendencies
ansible-galaxy install -r requirements.yaml --force
