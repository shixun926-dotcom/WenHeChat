package cn.wenheblue.blog.image;

import cn.wenheblue.blog.config.BlogProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

@Configuration
public class ImageStorageConfig {

    @Bean
    public ImageObjectStore imageObjectStore(BlogProperties properties) {
        String type = properties.getImages().getStorageType();
        if ("oss".equalsIgnoreCase(type)) {
            return new OssPrivateImageObjectStore(properties);
        }
        return new LocalImageObjectStore(properties);
    }
}
