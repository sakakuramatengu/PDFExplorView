#include "RARBookBridge.h"
#include <cassert>
#include <iostream>
#include <string>
static void check(const std::string& path, bool headerEncrypted, bool dataEncrypted) {
 int status=-1;
 auto *list=bev_rar_list(path.c_str(), nullptr, &status);
 if (headerEncrypted) { std::cout<<"header without password: "<<status<<std::endl; assert(!list && status==BEV_RAR_PASSWORD); }
 else { assert(list && status==BEV_RAR_OK); bev_rar_free_list(list); }
 list=bev_rar_list(path.c_str(), "password", &status);
 std::cout<<path<<" list count="<<bev_rar_count(list)<<" status="<<status<<std::endl;
 assert(list && status==BEV_RAR_OK);
 bool found=false;
 for(size_t i=0;i<bev_rar_count(list);++i) {
   const char* name=bev_rar_name(list,i);
   if(!name || !*name || !bev_rar_size(list,i)) continue;
   found=true;
   bool enc=bev_rar_encrypted(list,i);
   if(dataEncrypted) assert(enc);
   auto *data=bev_rar_extract(path.c_str(), "password", i, name, &status);
   std::cout<<"  "<<name<<" size="<<bev_rar_length(data)<<" status="<<status<<std::endl;
   assert(data && status==BEV_RAR_OK && bev_rar_length(data)==bev_rar_size(list,i));
   bev_rar_free_data(data);
   if(dataEncrypted) {
     data=bev_rar_extract(path.c_str(), "incorrect", i, name, &status);
     std::cout<<"  incorrect password status="<<status<<std::endl;
     assert(!data && status==BEV_RAR_PASSWORD);
     data=bev_rar_extract(path.c_str(), nullptr, i, name, &status);
     assert(!data && status==BEV_RAR_PASSWORD);
   }
 }
 assert(found);
 bev_rar_free_list(list);
}
int main() {
 check("test/test.rar",false,false);
 check("test/encrypted.rar",false,true);
 check("test/encrypted-header.rar",true,true);
 std::cout<<"ALL PASSED"<<std::endl;
}
