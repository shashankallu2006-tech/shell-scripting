#!/bin/bash

user_id=$(id_u)
logs_folder="/var/log/roboshop"
logs_file="${logs_folder}/${0}.log"
R="\e[31m"
G="\e[32m"
Y="\e[33m"
N="\e[0m"

timestamp(){
    date "+%F %T" 
}

###################################      MongoDB Setup       ########################################

if [ user_id -ne 0 ]; then
echo "Please run this script with sudo access.."
exit 1

fi

mkdir -p $logs_folder

validate(){
    if [ $1 -ne 0 ]; then
        echo -e "${2}..${R}FAILED${N}" | tee -a $logs_file
        exit 1
    else
        echo -e "${2}..${G}SUCCESS${N}" | tee -a $logs_file
    fi
}

echo "$(timestamp) [INFO] ==== Script started Execution =====" | tee -a $logs_file

cp mongo.repo vim /etc/yum.repos.d/mongo.repo
validate $? "Adding Mongo Repo"

dnf install mongodb-org -y &>> $logs_file
validate $? "Installing MongoDB"

systemctl enable mongod &>> $logs_file
systemctl start mongod &>> $logs_file
validate $? "Enabling and Starting MongoDB"

sed -i 's/127.0.0.1/0.0.0.0/' /etc/mongod.conf 
validate $? "Updating the listen address from 127.0.0.1 to 0.0.0.0 in /etc/mongod.conf"

systemctl restart mongod &>> $logs_file
validate $? "Restarting MongoDB Service "

echo "$(timestamp) [INFO] Script completed in $SECONDS seconds"
echo "$(timestamp) [INFO] ==== Script completed Execution =====" | tee -a $logs_file

##################################################################################################


####################################     REDIS     ##########################################


echo "$(timestamp) [INFO] ==== Script started Execution =====" | tee -a $logs_file

dnf module disable redis -y &>> $logs_file
dnf module enable redis:7 -y &>> $logs_file
dnf install redis -y &>> $logs_file
validate $? " Enabling and Installing Redis "

sed -i -e 's/^bind 127.0.0.1/bind 0.0.0.0/' -e 's/^protected-mode yes/protected-mode no/' /etc/redis/redis.conf
validate $? "Updating bind 127.0.0.1 -::1 to bind 0.0.0.0 -::1 and protected-mode yes to no"

systemctl enable redis &>> $logs_file
systemctl start redis &>> $logs_file
validate $? " Enabling and Starting Redis "

echo "$(timestamp) [INFO] Script completed in $SECONDS seconds"
echo "$(timestamp) [INFO] ==== Script completed Execution =====" | tee -a $logs_file

#################################################################################################

#########################################       MYSQL    ######################################

echo "$(timestamp) [INFO] ==== Script started Execution =====" | tee -a $logs_file

dnf module enable mysql:8.4 -y &>>logs_file
dnf install mysql-server -y &>>logs_file
validate $?

systemctl enable mysqld &>>logs_file
systemctl start mysqld &>>logs_file
validate $?

mysql_secure_installation --set-root-pass RoboShop@1 &>>logs_file
validate $? "Setting the root password "

echo "$(timestamp) [INFO] Script completed in $SECONDS seconds"
echo "$(timestamp) [INFO] ==== Script completed Execution =====" | tee -a $logs_file

###################################################################################################

#########################################   RABBITMQ    #######################################

echo "$(timestamp) [INFO] ==== Script started Execution =====" | tee -a $logs_file

cp rabbitmq.repo /etc/yum.repos.d/rabbitmq.repo
validate $? "Adding RabbitMQ repo"

dnf install erlang rabbitmq-server -y &>>logs_file
validate $? "Installing RabbitMQ "

systemctl enable rabbitmq-server &>>logs_file
systemctl start rabbitmq-server &>>logs_file
validiate $? " Enabling and Starting RabbitMQ "

rabbitmqctl list user | grep -qw "roboshop"
if [ $? -ne 0 ]; then
    rabbitmqctl add_user roboshop roboshop123 &>> $logs_file
    validate $? "Creating RabbitMQ user for Roboshop"    
else
    echo -e "$(timestamp) [INFO] RabbitMQ user already exist...${Y}SKIPPING${N}" 
fi

rabbitmqctl set_permissions -p / roboshop ".*" ".*" ".*" &>> $logs_file
validate $? "Setting permissions for RabbitMQ user for Roboshop"

echo "$(timestamp) [INFO] Script completed in $SECONDS seconds"
echo "$(timestamp) [INFO] ==== Script completed Execution =====" | tee -a $logs_file

###################################################################################################

#########################################   PAYMENT    ###########################################

echo "$(timestamp) [INFO] ==== Script started Execution =====" | tee -a $logs_file

dnf install python3.14 python3.14-pip -y &>> $logs_file
python3.14 --version &>> $logs_file
validate $? " Installing Python and checking Version "

id roboshop &>> $logs_file
if [ $? -ne 0 ]; then
    useradd --system --home /app --shell /sbin/nologin --comment "roboshop system user" roboshop &>> $logs_file
    validate $? "Creating system user"
else
    echo -e "$(timestamp) [INFO] System user roboshop already exist...${Y}SKIPPING${N}"
fi

rm -rf /app
validate $? "Removing old code"

mkdir -p /app
validate $? "Creating app directory"

curl -L -o /tmp/payment.zip https://raw.githubusercontent.com/daws-92s/roboshop-documentation/refs/heads/main/artifacts/payment-v4.zip &>> $logs_file
validate $? "Downloading payment"

cd /app
unzip /tmp/payment.zip &>> $logs_file
validate $? "Unzipping payment"

python3.14 -m venv /app/.venv &>> $logs_file
validate $? "Creating virtual environment"

/app/.venv/bin/pip install -r requirements.txt &>> $logs_file
validate $? "Installing dependencies"

sed -i "s/DOMAIN_NAME/$domain_name/g" "$scripts_dir/payment.service"
cp "$scripts_dir/payment.service" /etc/systemd/system/payment.service

systemctl daemon-reload &>> $logs_file
systemctl enable payment &>> $logs_file
systemctl restart payment &>> $logs_file
validate $? "Starting/Restaring payment"


echo "$(timestamp) [INFO] Script completed in $SECONDS seconds"
echo "$(timestamp) [INFO] ==== Script completed Execution =====" | tee -a $logs_file

###################################################################################################