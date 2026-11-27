FROM ubuntu:latest
RUN DEBIAN_FRONTEND=noninteractive dpkg --add-architecture i386
RUN DEBIAN_FRONTEND=noninteractive apt update -y
RUN DEBIAN_FRONTEND=noninteractive apt upgrade -y
RUN DEBIAN_FRONTEND=noninteractive apt install -y apt-utils
RUN DEBIAN_FRONTEND=noninteractive apt install -y jq \
	deluge* \
	python3-pip \
	python3-pycurl \
	python3-bs4 \
	screen \
	libmediainfo0v5 \
	unrar \
	curl \
	wget \
	supervisor \
	apt-utils \
	psmisc \
	net-tools \
	bind9-utils \
	iproute2 \
	iputils-ping \
	nmap \
	ffmpeg \
	libc6-i386 \
	libc6-x32

ADD supervisord.conf /etc/supervisor/
ADD software/jdk-18_linux-x64_bin.deb /tmp
RUN DEBIAN_FRONTEND=noninteractive dpkg -i /tmp/jdk-18_linux-x64_bin.deb
RUN update-alternatives --install "/usr/bin/java" "java" "/usr/lib/jvm/jdk-18/bin/java" 1
RUN update-alternatives --set java "/usr/lib/jvm/jdk-18/bin/java"
RUN java -version
# Ubuntu 26.04 removed apt-key. Restore it during the image build so the filebot key import works.
RUN DEBIAN_FRONTEND=noninteractive apt update -y \
	&& DEBIAN_FRONTEND=noninteractive apt install -y gnupg \
	&& wget -qO /tmp/apt-with-key.deb http://archive.ubuntu.com/ubuntu/pool/main/a/apt/apt_2.8.4ubuntu0.1_amd64.deb \
	&& dpkg-deb -x /tmp/apt-with-key.deb /tmp/apt-with-key \
	&& install -m 0755 /tmp/apt-with-key/usr/bin/apt-key /usr/bin/apt-key \
	&& rm -rf /tmp/apt-with-key /tmp/apt-with-key.deb \
	&& printf 'Dir::Etc::Trusted "trusted.gpg";\n' > /etc/apt/apt.conf.d/99legacy-trusted
RUN wget -qO - https://get.filebot.net/filebot/KEYS | apt-key add -
RUN echo "deb [arch=amd64] https://get.filebot.net/deb/ universal main" >> /etc/apt/sources.list
RUN DEBIAN_FRONTEND=noninteractive apt update -y
RUN DEBIAN_FRONTEND=noninteractive apt install -y filebot
RUN pip3 install requests plexapi --break-system-packages
RUN sed 's#/home/ubuntu#/data#g' -i /etc/passwd
CMD ["/usr/bin/supervisord", "-c", "/etc/supervisor/supervisord.conf"]
