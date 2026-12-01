resource "aws_db_subnet_group" "main" {
  name       = "dev-db-subnets"
  subnet_ids = module.vpc.private_subnet_ids
}

resource "aws_security_group" "db" {
  name        = "dev-db-sg"
  description = "Mysql from app only"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description     = "MySQL from seq group"
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.app.id]
  }
}

resource "aws_db_instance" "main" {
  identifier        = "dev-db"
  engine            = "mysql"
  engine_version    = 8.4
  instance_class    = "db.t3.micro"
  allocated_storage = 20
  db_name           = "appdb"
  username          = "admin"

  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false

  backup_retention_period = 0
  skip_final_snapshot     = true
}

output "db_secret_arn" {
  value = aws_db_instance.main.master_user_secret[0].secret_arn
}