#!/usr/bin/env bats

load 'helpers/bats-support/load'
load 'helpers/bats-assert/load'

@test "sanity: true exits 0" {
  run true
  assert_success
}
