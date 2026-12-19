# Deterministic values for data sources and computed attributes in offline tests.

mock_data "aws_availability_zones" {
  defaults = {
    names    = ["ap-northeast-1a", "ap-northeast-1c", "ap-northeast-1d"]
    zone_ids = ["apne1-az4", "apne1-az1", "apne1-az2"]
  }
}

mock_data "aws_caller_identity" {
  defaults = {
    account_id = "111111111111"
  }
}

mock_data "aws_region" {
  defaults = {
    region = "ap-northeast-1"
    name   = "ap-northeast-1"
  }
}

mock_data "aws_partition" {
  defaults = {
    partition = "aws"
  }
}

mock_data "aws_elb_service_account" {
  defaults = {
    arn = "arn:aws:iam::582318560864:root"
  }
}

mock_data "aws_route53_zone" {
  defaults = {
    zone_id = "Z0000000000000000000"
  }
}

mock_data "aws_iam_policy_document" {
  defaults = {
    json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
  }
}

mock_resource "aws_acm_certificate" {
  defaults = {
    arn = "arn:aws:acm:ap-northeast-1:111111111111:certificate/00000000-0000-0000-0000-000000000000"
    domain_validation_options = [{
      domain_name           = "metabase.example.com"
      resource_record_name  = "_x.metabase.example.com."
      resource_record_type  = "CNAME"
      resource_record_value = "_y.acm-validations.aws."
    }]
  }
}

mock_resource "aws_kms_key" {
  defaults = {
    arn = "arn:aws:kms:ap-northeast-1:111111111111:key/00000000-0000-0000-0000-000000000000"
  }
}

mock_resource "aws_s3_bucket" {
  defaults = {
    arn = "arn:aws:s3:::metabase-prod-logs-111111111111-ap-northeast-1"
  }
}

mock_resource "aws_secretsmanager_secret" {
  defaults = {
    arn = "arn:aws:secretsmanager:ap-northeast-1:111111111111:secret:/metabase/prod/x-AbCdEf"
  }
}

mock_resource "aws_iam_role" {
  defaults = {
    arn = "arn:aws:iam::111111111111:role/mock"
  }
}

mock_resource "aws_lb" {
  defaults = {
    arn        = "arn:aws:elasticloadbalancing:ap-northeast-1:111111111111:loadbalancer/app/metabase-prod-alb/0000000000000000"
    arn_suffix = "app/metabase-prod-alb/0000000000000000"
    dns_name   = "metabase-prod-alb-0.ap-northeast-1.elb.amazonaws.com"
    zone_id    = "Z14GRHDCWA56QT"
  }
}

mock_resource "aws_lb_target_group" {
  defaults = {
    arn        = "arn:aws:elasticloadbalancing:ap-northeast-1:111111111111:targetgroup/metabase-prod-tg/0000000000000000"
    arn_suffix = "targetgroup/metabase-prod-tg/0000000000000000"
  }
}

mock_resource "aws_sns_topic" {
  defaults = {
    arn = "arn:aws:sns:ap-northeast-1:111111111111:metabase-prod-alerts"
  }
}

mock_resource "aws_cloudwatch_log_group" {
  defaults = {
    arn = "arn:aws:logs:ap-northeast-1:111111111111:log-group:mock"
  }
}

mock_resource "aws_wafv2_web_acl" {
  defaults = {
    arn = "arn:aws:wafv2:ap-northeast-1:111111111111:regional/webacl/metabase-prod-waf/00000000-0000-0000-0000-000000000000"
  }
}
